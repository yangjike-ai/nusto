// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.

#if D5_EVIDENCE_HARNESS
import Darwin
import CryptoKit
import Foundation
import Security

enum D5EvidenceGateStore {
    static func publishStart(
        configuration: D5EvidenceConfiguration,
        beforeRename: (() throws -> Void)? = nil
    ) throws {
        try configuration.withStartGateParentFileDescriptor { parent, leaf in
            try publish(
                runID: configuration.runID,
                parentDescriptor: parent,
                leafName: leaf,
                beforeRename: beforeRename
            )
        }
    }

    static func publishContinue(configuration: D5EvidenceConfiguration) throws {
        try configuration.withContinueGateParentFileDescriptor { parent, leaf in
            try publish(
                runID: configuration.runID,
                parentDescriptor: parent,
                leafName: leaf,
                beforeRename: nil
            )
        }
    }

    static func waitForStart(
        configuration: D5EvidenceConfiguration,
        timeout: Duration = .seconds(60)
    ) async throws {
        try await wait(configuration: configuration, timeout: timeout) { body in
            try configuration.withStartGateParentFileDescriptor(body)
        }
    }

    static func waitForContinue(
        configuration: D5EvidenceConfiguration,
        timeout: Duration = .seconds(60)
    ) async throws {
        try await wait(configuration: configuration, timeout: timeout) { body in
            try configuration.withContinueGateParentFileDescriptor(body)
        }
    }

    private static func publish(
        runID: UUID,
        parentDescriptor: Int32,
        leafName: String,
        beforeRename: (() throws -> Void)?
    ) throws {
        let temporaryName = ".d5-gate-\(UUID().uuidString.lowercased()).tmp"
        let descriptor = temporaryName.withCString {
            openat(
                parentDescriptor,
                $0,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                mode_t(S_IRUSR | S_IWUSR)
            )
        }
        guard descriptor >= 0 else { throw D5EvidenceGateError.filesystem(errno) }
        defer { close(descriptor) }
        var renamed = false
        defer {
            if !renamed {
                temporaryName.withCString { _ = unlinkat(parentDescriptor, $0, 0) }
            }
        }
        try requireOwnedRegularFile(descriptor)
        let data = Data(runID.uuidString.utf8)
        var offset = 0
        while offset < data.count {
            let count = data.withUnsafeBytes { bytes in
                write(descriptor, bytes.baseAddress!.advanced(by: offset), data.count - offset)
            }
            if count > 0 { offset += count; continue }
            if count < 0, errno == EINTR { continue }
            throw D5EvidenceGateError.filesystem(errno)
        }
        guard fsync(descriptor) == 0 else {
            throw D5EvidenceGateError.filesystem(errno)
        }
        try beforeRename?()
        let renameResult = temporaryName.withCString { temporary in
            leafName.withCString { final in
                renameatx_np(
                    parentDescriptor,
                    temporary,
                    parentDescriptor,
                    final,
                    UInt32(RENAME_EXCL)
                )
            }
        }
        guard renameResult == 0 else { throw D5EvidenceGateError.filesystem(errno) }
        renamed = true
        try requireCurrentRegularFile(
            descriptor,
            parentDescriptor: parentDescriptor,
            leafName: leafName
        )
        guard fsync(parentDescriptor) == 0 else { throw D5EvidenceGateError.filesystem(errno) }
    }

    private static func wait(
        configuration: D5EvidenceConfiguration,
        timeout: Duration,
        withParent: (@escaping (Int32, String) throws -> Bool) throws -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        repeat {
            try Task.checkCancellation()
            try configuration.requireCurrentAuthority()
            if try withParent({ parent, leaf in
                try gateExists(
                    runID: configuration.runID,
                    parentDescriptor: parent,
                    leafName: leaf
                )
            }) {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        } while clock.now < deadline
        throw D5EvidenceGateError.timedOut
    }

    private static func gateExists(
        runID: UUID,
        parentDescriptor: Int32,
        leafName: String
    ) throws -> Bool {
        let descriptor = leafName.withCString {
            openat(parentDescriptor, $0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        }
        if descriptor < 0 {
            guard errno == ENOENT else { throw D5EvidenceGateError.filesystem(errno) }
            return false
        }
        defer { close(descriptor) }
        try requireOwnedRegularFile(descriptor)
        var bytes = [UInt8](repeating: 0, count: 64)
        let count = pread(descriptor, &bytes, bytes.count, 0)
        guard count >= 0, count < bytes.count,
              String(data: Data(bytes.prefix(count)), encoding: .utf8) == runID.uuidString else {
            throw D5EvidenceGateError.invalid
        }
        try requireCurrentRegularFile(
            descriptor,
            parentDescriptor: parentDescriptor,
            leafName: leafName
        )
        return true
    }

    private static func requireOwnedRegularFile(_ descriptor: Int32) throws {
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              metadata.st_uid == getuid() else {
            throw D5EvidenceGateError.invalid
        }
    }

    private static func requireCurrentRegularFile(
        _ descriptor: Int32,
        parentDescriptor: Int32,
        leafName: String
    ) throws {
        var descriptorMetadata = stat()
        var pathMetadata = stat()
        guard fstat(descriptor, &descriptorMetadata) == 0,
              leafName.withCString({ fstatat(parentDescriptor, $0, &pathMetadata, AT_SYMLINK_NOFOLLOW) }) == 0,
              descriptorMetadata.st_dev == pathMetadata.st_dev,
              descriptorMetadata.st_ino == pathMetadata.st_ino,
              (pathMetadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              pathMetadata.st_uid == getuid() else {
            throw D5EvidenceGateError.invalid
        }
    }
}

private enum D5EvidenceGateError: Error {
    case invalid
    case timedOut
    case filesystem(Int32)
}

struct D5InterruptedObservation: Equatable {
    let transactionID: UUID
    let phase: UpdateTransactionPhase
    let archiveURL: URL
    let stagedAppURL: URL?
    let partialBytes: Data
    let transactionCount: Int
    let ownershipRecord: UpdateArtifactQuarantineRecord
}

@MainActor
final class D5BlockingDownloader: UpdateDownloading {
    nonisolated static let partialBytes = Data("nusto-d5-partial-archive\n".utf8)

    private let onBlocked: @MainActor (D5InterruptedObservation) throws -> Void
    private var continuation: CheckedContinuation<Void, Error>?

    init(onBlocked: @escaping @MainActor (D5InterruptedObservation) throws -> Void) {
        self.onBlocked = onBlocked
    }

    func download(from _: URL, to destination: URL) async throws {
        try D5EvidenceScenarioFiles.writeExclusive(Self.partialBytes, to: destination)
        let observation = try D5EvidenceScenarioFiles.observation(
            archiveURL: destination,
            expectedPhase: .downloading,
            stagedAppURL: nil
        )
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                do {
                    try onBlocked(observation)
                } catch {
                    self.continuation = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    func cancel() {
        continuation?.resume(throwing: CancellationError())
        continuation = nil
    }
}

@MainActor
final class D5DeterministicDownloader: UpdateDownloading {
    static let archiveBytes = Data("nusto-d5-complete-archive\n".utf8)

    func download(from _: URL, to destination: URL) async throws {
        try D5EvidenceScenarioFiles.writeExclusive(Self.archiveBytes, to: destination)
    }
}

final class D5BlockingExtractor: UpdateArchiveExtracting {
    static let partialBytes = Data("nusto-d5-partial-staged-app\n".utf8)

    private let onBlocked: (D5InterruptedObservation) throws -> Void
    private let pause: () throws -> Void

    init(
        onBlocked: @escaping (D5InterruptedObservation) throws -> Void,
        pause: @escaping () throws -> Void
    ) {
        self.onBlocked = onBlocked
        self.pause = pause
    }

    func extractApp(from zipURL: URL, version _: String, stagingRoot: URL) throws -> URL {
        let appURL = stagingRoot.appendingPathComponent("Nusto.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: false)
        let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: false)
        try D5EvidenceScenarioFiles.writeExclusive(
            Self.partialBytes,
            to: contents.appendingPathComponent("partial.bin")
        )
        try onBlocked(D5EvidenceScenarioFiles.observation(
            archiveURL: zipURL,
            expectedPhase: .staging,
            stagedAppURL: appURL
        ))
        try pause()
        return appURL
    }
}

final class D5DeterministicExtractor: UpdateArchiveExtracting {
    func extractApp(from _: URL, version _: String, stagingRoot: URL) throws -> URL {
        let appURL = stagingRoot.appendingPathComponent("Nusto.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: false)
        return appURL
    }
}

final class D5CopyingExtractor: UpdateArchiveExtracting {
    private let configuration: D5EvidenceConfiguration
    private let sourceBinding: D5EvidenceSourceAppBinding

    init(
        configuration: D5EvidenceConfiguration,
        sourceBinding: D5EvidenceSourceAppBinding
    ) {
        self.configuration = configuration
        self.sourceBinding = sourceBinding
    }

    func extractApp(from _: URL, version _: String, stagingRoot: URL) throws -> URL {
        let transactionID = stagingRoot.deletingLastPathComponent().lastPathComponent
        guard stagingRoot.lastPathComponent == "Staging",
              UUID(uuidString: transactionID)?.uuidString == transactionID,
              stagingRoot.standardizedFileURL == configuration.updatesRoot
                .appendingPathComponent(transactionID, isDirectory: true)
                .appendingPathComponent("Staging", isDirectory: true)
                .standardizedFileURL else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallPath(stagingRoot.path)
        }
        let appURL = stagingRoot.appendingPathComponent("Nusto.app", isDirectory: true)
        try sourceBinding.requireCurrent()
        try configuration.withRunRootFileDescriptor { runRoot in
            let updates = try D5EvidenceDescriptorDirectory.open(parent: runRoot, name: "Updates")
            let transaction = try D5EvidenceDescriptorDirectory.open(
                parent: updates.rawValue,
                name: transactionID
            )
            let staging = try D5EvidenceDescriptorDirectory.open(
                parent: transaction.rawValue,
                name: "Staging"
            )
            try sourceBinding.copyApp(to: staging.rawValue, name: "Nusto.app")
        }
        try sourceBinding.requireCurrent()
        return appURL
    }
}

@MainActor
final class D5EvidenceControllerEnvironment: UpdateControllerEnvironment {
    nonisolated static let expectedSHA256 = String(repeating: "a", count: 64)
    static let updateFixture = HeartbeatUpdateInfo(
        version: "9999.0.0",
        downloadUrl: "https://d5.invalid/nusto.zip",
        sha256: expectedSHA256,
        mandatory: false,
        minSupportedVersion: nil,
        notes: nil,
        publishedAt: nil
    )

    let currentVersion = "0.1.0"
    let expectedBundleID = D5EvidenceConfiguration.requiredBundleIdentifier
    let signingRequirement = UpdateSigningRequirement(teamID: nil, commonName: nil)
    let downloader: UpdateDownloading
    let hasher: UpdateHashing = D5DeterministicHasher()
    let extractor: UpdateArchiveExtracting
    let bundleVerifier: UpdateBundleVerifying = D5NoopBundleVerifier()
    let signatureVerifier: UpdateSignatureVerifying = D5NoopSignatureVerifier()
    let installer: UpdateInstalling
    let updateInfrastructure: UpdateControllerInfrastructure?

    init(
        configuration: D5EvidenceConfiguration,
        ownerIdentity: UpdateProcessIdentity,
        downloader: UpdateDownloading,
        extractor: UpdateArchiveExtracting,
        installer: UpdateInstalling = D5NoopInstaller()
    ) throws {
        try configuration.requireCurrentAuthority()
        let store = try UpdateArtifactStore(root: configuration.updatesRoot)
        let coordinator = try UpdateTransactionCoordinator(
            root: configuration.updatesRoot,
            ownerIdentity: ownerIdentity,
            identityChecker: LiveUpdateProcessIdentityChecker()
        )
        guard store.rootIdentity == coordinator.rootIdentity else {
            throw D5EvidenceHarnessError.invalidConfiguration
        }
        self.downloader = downloader
        self.extractor = extractor
        self.installer = installer
        updateInfrastructure = UpdateControllerInfrastructure(
            transactionCoordinator: coordinator,
            artifactStore: store
        )
        try configuration.requireCurrentAuthority()
    }
}

private final class D5DeterministicHasher: UpdateHashing {
    func sha256Hex(of _: URL) throws -> String {
        D5EvidenceControllerEnvironment.expectedSHA256
    }
}

private final class D5NoopBundleVerifier: UpdateBundleVerifying {
    func verifyBundle(at _: URL, expectedBundleID _: String, targetVersion _: String, currentVersion _: String) throws {}
}

private final class D5NoopSignatureVerifier: UpdateSignatureVerifying {
    func verifySignature(at _: URL, requirement _: UpdateSigningRequirement) throws {}
}

@MainActor
private final class D5NoopInstaller: UpdateInstalling {
    func installAndRelaunch(ready _: UpdateReady, lease _: UpdateTransactionLease) async throws {}
}

private final class D5EvidenceFilesystemAuthority {
    private let currentDescriptor: Int32
    private let updatesDescriptor: Int32

    init(
        currentDescriptor: Int32,
        updatesDescriptor: Int32
    ) throws {
        self.currentDescriptor = try Self.duplicateOwnedDirectory(currentDescriptor)
        do {
            self.updatesDescriptor = try Self.duplicateOwnedDirectory(updatesDescriptor)
        } catch {
            close(self.currentDescriptor)
            throw error
        }
    }

    deinit {
        close(updatesDescriptor)
        close(currentDescriptor)
    }

    func makeSession(scriptURL: URL) throws -> D5EvidenceFilesystemSession {
        let transactionID = scriptURL.deletingLastPathComponent().lastPathComponent
        guard scriptURL.lastPathComponent == "install.zsh",
              UUID(uuidString: transactionID)?.uuidString == transactionID else {
            throw D5EvidenceHarnessError.invalidDescriptorOperation
        }
        let transaction = transactionID.withCString {
            openat(
                updatesDescriptor,
                $0,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            )
        }
        guard transaction >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        defer { close(transaction) }
        let staging = "Staging".withCString {
            openat(transaction, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard staging >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        defer { close(staging) }
        return try D5EvidenceFilesystemSession(
            current: currentDescriptor,
            updates: updatesDescriptor,
            transaction: transaction,
            staging: staging
        )
    }

    private static func duplicateOwnedDirectory(_ descriptor: Int32) throws -> Int32 {
        let duplicate = fcntl(descriptor, F_DUPFD_CLOEXEC, 204)
        guard duplicate >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        var metadata = stat()
        guard fstat(duplicate, &metadata) == 0,
              metadata.st_uid == getuid(),
              metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else {
            close(duplicate)
            throw D5EvidenceHarnessError.invalidDescriptorOperation
        }
        return duplicate
    }
}

final class D5EvidenceFilesystemSession {
    let descriptors: D5UpdateInstallerDescriptorSet
    private var installBaseline: (
        current: UpdateFilesystemIdentity,
        updates: UpdateFilesystemIdentity,
        transaction: UpdateFilesystemIdentity,
        stagedApp: UpdateFilesystemIdentity
    )?

    init(
        current: Int32,
        updates: Int32,
        transaction: Int32,
        staging: Int32,
        duplicate: (Int32) -> Int32 = { fcntl($0, F_DUPFD_CLOEXEC, 204) }
    ) throws {
        var copies: [Int32] = []
        do {
            for source in [current, updates, transaction, staging] {
                let copy = duplicate(source)
                guard copy >= 0 else {
                    throw D5EvidenceHarnessError.filesystem(errno)
                }
                guard copy >= 204 else {
                    close(copy)
                    throw D5EvidenceHarnessError.invalidDescriptorOperation
                }
                copies.append(copy)
            }
            descriptors = D5UpdateInstallerDescriptorSet(
                current: copies[0],
                updates: copies[1],
                transaction: copies[2],
                staging: copies[3]
            )
        } catch {
            copies.forEach { close($0) }
            throw error
        }
    }

    deinit {
        close(descriptors.staging)
        close(descriptors.transaction)
        close(descriptors.updates)
        close(descriptors.current)
    }

    func scriptSnapshot() throws -> Data {
        let descriptor = "install.zsh".withCString {
            openat(
                descriptors.transaction,
                $0,
                O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC
            )
        }
        guard descriptor >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        defer { close(descriptor) }
        var initial = stat()
        guard fstat(descriptor, &initial) == 0,
              initial.st_uid == getuid(),
              initial.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              initial.st_size > 0,
              initial.st_size <= 60 * 1_024 else {
            throw D5EvidenceHarnessError.invalidDescriptorOperation
        }
        var path = stat()
        guard "install.zsh".withCString({
            fstatat(descriptors.transaction, $0, &path, AT_SYMLINK_NOFOLLOW)
        }) == 0,
        Self.stable(initial, path) else {
            throw D5EvidenceHarnessError.invalidDescriptorOperation
        }
        var data = Data(count: Int(initial.st_size))
        let dataCount = data.count
        var offset = 0
        while offset < dataCount {
            let remaining = dataCount - offset
            let count = data.withUnsafeMutableBytes { bytes in
                pread(descriptor, bytes.baseAddress!.advanced(by: offset), remaining, off_t(offset))
            }
            if count > 0 { offset += count; continue }
            if count < 0, errno == EINTR { continue }
            throw D5EvidenceHarnessError.filesystem(count == 0 ? EIO : errno)
        }
        var final = stat()
        guard fstat(descriptor, &final) == 0,
              "install.zsh".withCString({
                  fstatat(descriptors.transaction, $0, &path, AT_SYMLINK_NOFOLLOW)
              }) == 0,
              Self.stable(initial, final),
              Self.stable(final, path) else {
            throw D5EvidenceHarnessError.invalidDescriptorOperation
        }
        guard let current = Self.identity(descriptors.current),
              let updates = Self.identity(descriptors.updates),
              let transaction = Self.identity(descriptors.transaction),
              let stagedApp = Self.currentDirectoryIdentity(
                  parent: descriptors.staging,
                  name: "Nusto.app"
              ) else {
            throw D5EvidenceHarnessError.invalidDescriptorOperation
        }
        installBaseline = (current, updates, transaction, stagedApp)
        return data
    }

    func requireSuccessfulInstallPostconditions(
        transactionID: UUID
    ) throws {
        guard let installBaseline,
              Self.identity(descriptors.current) == installBaseline.current,
              Self.identity(descriptors.updates) == installBaseline.updates,
              Self.identity(descriptors.transaction) == installBaseline.transaction,
              Self.currentDirectoryIdentity(
                  parent: descriptors.current,
                  name: "Nusto.app"
              ) == installBaseline.stagedApp,
              Self.isAbsent(parent: descriptors.updates, name: transactionID.uuidString),
              Self.isAbsent(parent: descriptors.transaction, name: "Staging") else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallHandoff
        }
    }

    private static func identity(_ descriptor: Int32) -> UpdateFilesystemIdentity? {
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              metadata.st_uid == getuid(),
              metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { return nil }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(metadata.st_dev)),
            inode: UInt64(metadata.st_ino)
        )
    }

    private static func currentDirectoryIdentity(
        parent: Int32,
        name: String
    ) -> UpdateFilesystemIdentity? {
        var metadata = stat()
        guard name.withCString({
            fstatat(parent, $0, &metadata, AT_SYMLINK_NOFOLLOW)
        }) == 0,
        metadata.st_uid == getuid(),
        metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { return nil }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(metadata.st_dev)),
            inode: UInt64(metadata.st_ino)
        )
    }

    private static func isAbsent(parent: Int32, name: String) -> Bool {
        var metadata = stat()
        let result = name.withCString {
            fstatat(parent, $0, &metadata, AT_SYMLINK_NOFOLLOW)
        }
        return result != 0 && errno == ENOENT
    }

    private static func stable(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev
            && lhs.st_ino == rhs.st_ino
            && lhs.st_gen == rhs.st_gen
            && lhs.st_mode == rhs.st_mode
            && lhs.st_uid == rhs.st_uid
            && lhs.st_size == rhs.st_size
            && lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec
            && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec
            && lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec
            && lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
    }

}

final class D5UpdateBrokerController: @unchecked Sendable {
    let identity: UpdateProcessIdentity
    private(set) var exitStatus: Int32?

    private let socket: Int32
    private let process: D5EvidenceProcessGroupHelper
    private var reaped = false

    init(
        executableURL: URL,
        filesystemSession: D5EvidenceFilesystemSession,
        observeCleanup: @escaping @Sendable (D5EvidenceProcessCleanupEvent) throws -> Void,
        lookupProcessIdentity: @escaping @Sendable (Int32) -> UpdateProcessIdentity?,
        brokerHandshakeObserver: @escaping @Sendable (Int32) throws -> Void = { _ in },
        brokerAuthorityObserver: @escaping @Sendable (Int32) throws -> Void = { _ in }
    ) throws {
        let sockets = try D5UpdateBrokerWire.socketPair()
        var keepParentSocket = false
        defer {
            close(sockets.child)
            if !keepParentSocket { close(sockets.parent) }
        }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else {
            throw D5EvidenceHarnessError.helperFailed
        }
        defer { posix_spawnattr_destroy(&attributes) }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else {
            throw D5EvidenceHarnessError.helperFailed
        }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let actionsValid = posix_spawn_file_actions_adddup2(
            &actions,
            sockets.child,
            D5UpdateBrokerWire.inheritedBrokerFD
        ) == 0
            && posix_spawn_file_actions_addclose(&actions, sockets.parent) == 0
            && posix_spawn_file_actions_addclose(&actions, sockets.child) == 0
            && [
                D5UpdateInstallerDescriptorSet.currentFD,
                D5UpdateInstallerDescriptorSet.updatesFD,
                D5UpdateInstallerDescriptorSet.transactionFD,
                D5UpdateInstallerDescriptorSet.stagingFD,
            ].filter { fcntl($0, F_GETFD) >= 0 }.allSatisfy {
                posix_spawn_file_actions_addclose(&actions, $0) == 0
            }
        guard actionsValid,
              posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP)) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0 else {
            throw D5EvidenceHarnessError.helperFailed
        }
        let nonce = UUID()
        let rawArguments = [
            executableURL.path,
            "--internal-d5-update-broker",
            nonce.uuidString,
        ]
        let arguments = rawArguments.map { value in value.withCString { strdup($0) } }
        guard arguments.allSatisfy({ $0 != nil }) else {
            arguments.forEach { free($0) }
            throw D5EvidenceHarnessError.helperFailed
        }
        defer { arguments.forEach { free($0) } }
        var argv = arguments + [nil]
        var pid: Int32 = 0
        let spawnStatus = executableURL.path.withCString {
            posix_spawn(&pid, $0, &actions, &attributes, &argv, environ)
        }
        let spawnedPGID = pid > 0 ? getpgid(pid) : -1
        guard spawnStatus == 0, pid > 0, spawnedPGID == pid else {
            if pid > 0 { _ = Darwin.kill(pid, SIGKILL) }
            var status: Int32 = 0
            if pid > 0 { _ = waitpid(pid, &status, 0) }
            throw D5EvidenceHarnessError.helperFailed
        }
        let brokerIdentity: UpdateProcessIdentity
        do {
            brokerIdentity = try Self.awaitIdentity(
                pid: pid,
                lookupProcessIdentity: lookupProcessIdentity
            )
        } catch {
            try D5EvidenceProcessGroupHelper.cleanupSpawnPrecisely(pid: pid)
            throw D5EvidenceHarnessError.helperCleanupFailed
        }
        let brokerProcess = D5EvidenceProcessGroupHelper(
            identity: brokerIdentity,
            observeCleanup: observeCleanup,
            lookupProcessIdentity: lookupProcessIdentity
        )
        do {
            var pollDescriptor = pollfd(fd: sockets.parent, events: Int16(POLLIN), revents: 0)
            guard poll(&pollDescriptor, 1, 2_000) == 1,
                  pollDescriptor.revents & Int16(POLLIN) != 0 else {
                throw D5EvidenceHarnessError.helperFailed
            }
            let hello = try D5UpdateBrokerWire.readLine(from: sockets.parent)
                .split(separator: " ", omittingEmptySubsequences: false)
            guard hello.count == 5,
                  hello[0] == "hello",
                  hello[1] == nonce.uuidString,
                  Int32(hello[2]) == brokerIdentity.pid,
                  UInt64(hello[3]) == brokerIdentity.startSeconds,
                  UInt64(hello[4]) == brokerIdentity.startMicroseconds,
                  try Self.isTrustedBroker(pid: pid) else {
                throw D5EvidenceHarnessError.processIdentityMismatch
            }
            try brokerHandshakeObserver(pid)
            try brokerAuthorityObserver(pid)
            try D5UpdateBrokerWire.sendAuthority(
                filesystemSession.descriptors,
                to: sockets.parent
            )
        } catch {
            try D5EvidenceProcessGroupHelper.cleanupSpawnPrecisely(brokerProcess)
            throw D5EvidenceHarnessError.helperCleanupFailed
        }
        identity = brokerIdentity
        socket = sockets.parent
        process = brokerProcess
        keepParentSocket = true
    }

    deinit { close(socket) }

    func helperSocket() -> Int32 { socket }

    func shutdownAndReap() throws {
        guard !reaped else { return }
        var cleanupFailed = false
        do {
            try D5UpdateBrokerWire.writeLine("shutdown", to: socket)
            guard try D5UpdateBrokerWire.readLine(from: socket) == "ok" else {
                throw D5EvidenceHarnessError.helperFailed
            }
            process.waitUntilExit()
            if process.recordedCleanupFailure != nil {
                throw D5EvidenceHarnessError.helperCleanupFailed
            }
        } catch {
            cleanupFailed = true
            do {
                try process.terminateAndReap()
            } catch {
                throw D5EvidenceHarnessError.helperCleanupFailed
            }
        }
        exitStatus = process.observedExitStatus
        reaped = true
        guard exitStatus != nil,
              UpdateProcessIdentity.lookup(pid: identity.pid) == nil else {
            throw D5EvidenceHarnessError.processDidNotTerminate
        }
        if cleanupFailed || process.recordedCleanupFailure != nil {
            throw D5EvidenceHarnessError.helperCleanupFailed
        }
    }

    private static func awaitIdentity(
        pid: Int32,
        lookupProcessIdentity: @escaping @Sendable (Int32) -> UpdateProcessIdentity?
    ) throws -> UpdateProcessIdentity {
        for _ in 0..<100 {
            if let identity = lookupProcessIdentity(pid), getpgid(pid) == pid {
                return identity
            }
            usleep(10_000)
        }
        do {
            try D5EvidenceProcessGroupHelper.cleanupUnidentifiedSpawn(pid: pid)
        } catch {
            throw D5EvidenceHarnessError.helperCleanupFailed
        }
        throw D5EvidenceHarnessError.processIdentityMismatch
    }

    private static func isTrustedBroker(pid: Int32) throws -> Bool {
        var guest: SecCode?
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess,
              let guest else { return false }
        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode else { return false }
        return try signingIdentity(guest) == signingIdentity(selfCode)
    }

    private static func signingIdentity(_ code: SecCode) throws -> D5BrokerSigningIdentity {
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess,
              let staticCode else { throw D5EvidenceHarnessError.processIdentityMismatch }
        var rawInfo: CFDictionary?
        guard SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &rawInfo
        ) == errSecSuccess,
        let info = rawInfo as? [String: Any],
        let identifier = info[kSecCodeInfoIdentifier as String] as? String,
        let unique = info[kSecCodeInfoUnique as String] as? Data,
        !identifier.isEmpty,
        !unique.isEmpty else {
            throw D5EvidenceHarnessError.processIdentityMismatch
        }
        return D5BrokerSigningIdentity(identifier: identifier, cdHash: unique)
    }
}

private struct D5BrokerSigningIdentity: Equatable {
    let identifier: String
    let cdHash: Data
}

final class D5RecordingZshInstallLauncher: UpdateInstallProcessLaunching, @unchecked Sendable {
    private(set) var launchedScriptURL: URL?
    private(set) var helperIdentity: UpdateProcessIdentity?
    private(set) var launchFailure: Error?
    private(set) var waitForExitCallCount = 0
    var helperExitStatus: Int32? { helper?.observedExitStatus }
    var brokerIdentity: UpdateProcessIdentity? { broker?.identity }
    var brokerExitStatus: Int32? { broker?.exitStatus }
    private var helper: D5EvidenceProcessGroupHelper?
    private var broker: D5UpdateBrokerController?
    private var filesystemSession: D5EvidenceFilesystemSession?
    private var filesystemAuthority: D5EvidenceFilesystemAuthority?
    private var brokerExecutableURL: URL?
    private let observeCleanup: @Sendable (D5EvidenceProcessCleanupEvent) throws -> Void
    private let lookupProcessIdentity: @Sendable (Int32) -> UpdateProcessIdentity?
    private let brokerHandshakeObserver: @Sendable (Int32) throws -> Void
    private let brokerAuthorityObserver: @Sendable (Int32) throws -> Void
    private let snapshotWriteObserver: @Sendable (Int32) throws -> Void

    init(
        observeCleanup: @escaping @Sendable (
            D5EvidenceProcessCleanupEvent
        ) throws -> Void = { _ in },
        lookupProcessIdentity: @escaping @Sendable (Int32) -> UpdateProcessIdentity? = {
            UpdateProcessIdentity.lookup(pid: $0)
        },
        brokerHandshakeObserver: @escaping @Sendable (Int32) throws -> Void = { _ in },
        brokerAuthorityObserver: @escaping @Sendable (Int32) throws -> Void = { _ in },
        snapshotWriteObserver: @escaping @Sendable (Int32) throws -> Void = { _ in }
    ) {
        self.observeCleanup = observeCleanup
        self.lookupProcessIdentity = lookupProcessIdentity
        self.brokerHandshakeObserver = brokerHandshakeObserver
        self.brokerAuthorityObserver = brokerAuthorityObserver
        self.snapshotWriteObserver = snapshotWriteObserver
    }

    func configureFilesystemAuthority(
        currentDescriptor: Int32,
        updatesDescriptor: Int32,
        brokerExecutableURL: URL
    ) throws {
        guard launchedScriptURL == nil, filesystemAuthority == nil else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallHandoff
        }
        filesystemAuthority = try D5EvidenceFilesystemAuthority(
            currentDescriptor: currentDescriptor,
            updatesDescriptor: updatesDescriptor
        )
        self.brokerExecutableURL = brokerExecutableURL
    }

    func launch(scriptURL: URL) throws -> any LaunchedUpdateHelper {
        do {
            return try launchOnce(scriptURL: scriptURL)
        } catch {
            launchFailure = error
            throw error
        }
    }

    private func launchOnce(scriptURL: URL) throws -> any LaunchedUpdateHelper {
        guard launchedScriptURL == nil else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallHandoff
        }
        launchedScriptURL = scriptURL
        let filesystemSession = try filesystemAuthority?.makeSession(scriptURL: scriptURL)
        let helper: D5EvidenceProcessGroupHelper
        if let filesystemSession {
            guard let brokerExecutableURL else {
                throw D5EvidenceHarnessError.invalidSuccessfulInstallHandoff
            }
            let snapshot = try filesystemSession.scriptSnapshot()
            let broker = try D5UpdateBrokerController(
                executableURL: brokerExecutableURL,
                filesystemSession: filesystemSession,
                observeCleanup: observeCleanup,
                lookupProcessIdentity: lookupProcessIdentity,
                brokerHandshakeObserver: brokerHandshakeObserver,
                brokerAuthorityObserver: brokerAuthorityObserver
            )
            do {
                helper = try D5EvidenceProcessGroupHelper.launchSnapshot(
                    snapshot,
                    brokerSocket: broker.helperSocket(),
                    observeCleanup: observeCleanup,
                    lookupProcessIdentity: lookupProcessIdentity,
                    snapshotWriteObserver: snapshotWriteObserver
                )
            } catch {
                do {
                    try broker.shutdownAndReap()
                } catch {
                    throw D5EvidenceHarnessError.helperCleanupFailed
                }
                throw error
            }
            self.broker = broker
            self.filesystemSession = filesystemSession
        } else {
            helper = try D5EvidenceProcessGroupHelper.launch(
                scriptURL: scriptURL,
                observeCleanup: observeCleanup,
                lookupProcessIdentity: lookupProcessIdentity
            )
        }
        self.helper = helper
        helperIdentity = helper.identity
        return helper
    }

    func waitForExit(timeout: Duration) async throws -> Int32 {
        waitForExitCallCount += 1
        guard let helper else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallHandoff
        }
        do {
            let status = try await helper.waitForExit(timeout: timeout)
            try broker?.shutdownAndReap()
            return status
        } catch {
            do {
                try broker?.shutdownAndReap()
            } catch {
                throw D5EvidenceHarnessError.helperCleanupFailed
            }
            throw error
        }
    }

    func terminateAndReapIfNeeded() throws {
        let recordedFailure = helper?.takeRecordedCleanupFailure()
        var cleanupFailed = recordedFailure != nil
        do {
            try helper?.terminateAndReap()
        } catch {
            cleanupFailed = true
        }
        do {
            try broker?.shutdownAndReap()
        } catch {
            cleanupFailed = true
        }
        if helper?.recordedCleanupFailure != nil {
            cleanupFailed = true
        }
        if cleanupFailed {
            throw D5EvidenceHarnessError.helperCleanupFailed
        }
    }

    func requireSuccessfulInstallPostconditions(
        transactionID: UUID
    ) throws {
        guard let filesystemSession else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallHandoff
        }
        try filesystemSession.requireSuccessfulInstallPostconditions(
            transactionID: transactionID
        )
    }

}

enum D5EvidenceProcessCleanupEvent: Sendable {
    case beforeGroupSignal(Int32, leaderPID: Int32)
    case beforeLeaderReap(Int32)
}

final class D5EvidenceProcessGroupHelper: LaunchedUpdateHelper, @unchecked Sendable {
    let identity: UpdateProcessIdentity
    let processGroupID: Int32

    private let lock = NSLock()
    private var waitStatus: Int32?
    private var cleanupFailure: Error?
    private let observeCleanup: @Sendable (D5EvidenceProcessCleanupEvent) throws -> Void
    private let lookupProcessIdentity: @Sendable (Int32) -> UpdateProcessIdentity?

    var recordedCleanupFailure: Error? { lock.withLock { cleanupFailure } }
    var observedExitStatus: Int32? {
        lock.withLock { waitStatus.map(Self.exitCode) }
    }

    fileprivate init(
        identity: UpdateProcessIdentity,
        observeCleanup: @escaping @Sendable (
            D5EvidenceProcessCleanupEvent
        ) throws -> Void,
        lookupProcessIdentity: @escaping @Sendable (Int32) -> UpdateProcessIdentity?
    ) {
        self.identity = identity
        self.processGroupID = identity.pid
        self.observeCleanup = observeCleanup
        self.lookupProcessIdentity = lookupProcessIdentity
    }

    fileprivate static func launch(
        scriptURL: URL,
        filesystemSession: D5EvidenceFilesystemSession? = nil,
        observeCleanup: @escaping @Sendable (
            D5EvidenceProcessCleanupEvent
        ) throws -> Void = { _ in },
        lookupProcessIdentity: @escaping @Sendable (Int32) -> UpdateProcessIdentity? = {
            UpdateProcessIdentity.lookup(pid: $0)
        }
    ) throws -> D5EvidenceProcessGroupHelper {
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else {
            throw D5EvidenceHarnessError.helperFailed
        }
        defer { posix_spawnattr_destroy(&attributes) }
        var fileActions: posix_spawn_file_actions_t?
        if let filesystemSession {
            guard posix_spawn_file_actions_init(&fileActions) == 0 else {
                throw D5EvidenceHarnessError.helperFailed
            }
            let pairs = [
                (filesystemSession.descriptors.current, D5UpdateInstallerDescriptorSet.currentFD),
                (filesystemSession.descriptors.updates, D5UpdateInstallerDescriptorSet.updatesFD),
                (filesystemSession.descriptors.transaction, D5UpdateInstallerDescriptorSet.transactionFD),
                (filesystemSession.descriptors.staging, D5UpdateInstallerDescriptorSet.stagingFD),
            ]
            let actionsValid = pairs.allSatisfy { source, destination in
                posix_spawn_file_actions_adddup2(&fileActions, source, destination) == 0
            } && pairs.allSatisfy { source, _ in
                posix_spawn_file_actions_addclose(&fileActions, source) == 0
            }
            guard actionsValid else {
                posix_spawn_file_actions_destroy(&fileActions)
                throw D5EvidenceHarnessError.helperFailed
            }
        }
        defer {
            if filesystemSession != nil {
                posix_spawn_file_actions_destroy(&fileActions)
            }
        }
        guard posix_spawnattr_setflags(
            &attributes,
            Int16(POSIX_SPAWN_SETPGROUP)
        ) == 0,
        posix_spawnattr_setpgroup(&attributes, 0) == 0 else {
            throw D5EvidenceHarnessError.helperFailed
        }
        let arguments = ["/bin/zsh", scriptURL.path].map { value in
            value.withCString { strdup($0) }
        }
        guard arguments.allSatisfy({ $0 != nil }) else {
            arguments.forEach { free($0) }
            throw D5EvidenceHarnessError.helperFailed
        }
        defer { arguments.forEach { free($0) } }
        var argv = arguments + [nil]
        var pid: Int32 = 0
        let spawnResult = "/bin/zsh".withCString {
            if filesystemSession == nil {
                posix_spawn(&pid, $0, nil, &attributes, &argv, environ)
            } else {
                posix_spawn(&pid, $0, &fileActions, &attributes, &argv, environ)
            }
        }
        guard spawnResult == 0, pid > 0, getpgid(pid) == pid else {
            if pid > 0 { _ = Darwin.kill(pid, SIGKILL) }
            var status: Int32 = 0
            if pid > 0 { _ = waitpid(pid, &status, 0) }
            throw D5EvidenceHarnessError.helperFailed
        }
        for _ in 0..<100 {
            if let identity = lookupProcessIdentity(pid),
               getpgid(pid) == pid {
                return D5EvidenceProcessGroupHelper(
                    identity: identity,
                    observeCleanup: observeCleanup,
                    lookupProcessIdentity: lookupProcessIdentity
                )
            }
            usleep(10_000)
        }
        do {
            try cleanupUnidentifiedSpawn(pid: pid)
        } catch {
            throw D5EvidenceHarnessError.helperCleanupFailed
        }
        throw D5EvidenceHarnessError.processIdentityMismatch
    }

    fileprivate static func launchSnapshot(
        _ script: Data,
        brokerSocket: Int32,
        observeCleanup: @escaping @Sendable (
            D5EvidenceProcessCleanupEvent
        ) throws -> Void = { _ in },
        lookupProcessIdentity: @escaping @Sendable (Int32) -> UpdateProcessIdentity? = {
            UpdateProcessIdentity.lookup(pid: $0)
        },
        snapshotWriteObserver: @escaping @Sendable (Int32) throws -> Void = { _ in }
    ) throws -> D5EvidenceProcessGroupHelper {
        guard !script.isEmpty, script.count <= 60 * 1_024 else {
            throw D5EvidenceHarnessError.invalidDescriptorOperation
        }
        var rawPipes: [Int32] = [-1, -1]
        guard Darwin.pipe(&rawPipes) == 0 else {
            throw D5EvidenceHarnessError.filesystem(errno)
        }
        let sources = try normalizeSnapshotSpawnSources(
            input: rawPipes[0],
            writer: rawPipes[1],
            brokerSocket: brokerSocket
        )
        let input = sources.input
        let writer = sources.writer
        let brokerSource = sources.broker
        defer {
            close(brokerSource)
            close(writer)
            close(input)
        }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else {
            throw D5EvidenceHarnessError.helperFailed
        }
        defer { posix_spawnattr_destroy(&attributes) }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else {
            throw D5EvidenceHarnessError.helperFailed
        }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let actionsValid = posix_spawn_file_actions_adddup2(&actions, input, STDIN_FILENO) == 0
            && posix_spawn_file_actions_adddup2(
                &actions,
                brokerSource,
                InstallScriptDescriptorOperations.helperBrokerFD
            ) == 0
            && posix_spawn_file_actions_addclose(&actions, input) == 0
            && posix_spawn_file_actions_addclose(&actions, writer) == 0
            && posix_spawn_file_actions_addclose(&actions, brokerSource) == 0
            && [
                D5UpdateBrokerWire.inheritedBrokerFD,
                D5UpdateInstallerDescriptorSet.currentFD,
                D5UpdateInstallerDescriptorSet.updatesFD,
                D5UpdateInstallerDescriptorSet.transactionFD,
                D5UpdateInstallerDescriptorSet.stagingFD,
            ].filter { fcntl($0, F_GETFD) >= 0 }.allSatisfy {
                posix_spawn_file_actions_addclose(&actions, $0) == 0
            }
        guard actionsValid,
              posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP)) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0 else {
            throw D5EvidenceHarnessError.helperFailed
        }
        let rawArguments = ["/bin/zsh", "-s"]
        let arguments = rawArguments.map { value in value.withCString { strdup($0) } }
        guard arguments.allSatisfy({ $0 != nil }) else {
            arguments.forEach { free($0) }
            throw D5EvidenceHarnessError.helperFailed
        }
        defer { arguments.forEach { free($0) } }
        var argv = arguments + [nil]
        var pid: Int32 = 0
        let spawnStatus = "/bin/zsh".withCString {
            posix_spawn(&pid, $0, &actions, &attributes, &argv, environ)
        }
        guard spawnStatus == 0, pid > 0, getpgid(pid) == pid else {
            if pid > 0 { _ = Darwin.kill(pid, SIGKILL) }
            var status: Int32 = 0
            if pid > 0 { _ = waitpid(pid, &status, 0) }
            throw D5EvidenceHarnessError.helperFailed
        }
        do {
            try snapshotWriteObserver(pid)
            var offset = 0
            while offset < script.count {
                let count = script.withUnsafeBytes { bytes in
                    Darwin.write(writer, bytes.baseAddress!.advanced(by: offset), script.count - offset)
                }
                if count > 0 { offset += count; continue }
                if count < 0, errno == EINTR { continue }
                throw D5EvidenceHarnessError.filesystem(errno)
            }
            for _ in 0..<100 {
                if let identity = lookupProcessIdentity(pid), getpgid(pid) == pid {
                    return D5EvidenceProcessGroupHelper(
                        identity: identity,
                        observeCleanup: observeCleanup,
                        lookupProcessIdentity: lookupProcessIdentity
                    )
                }
                usleep(10_000)
            }
            try cleanupUnidentifiedSpawn(pid: pid)
            throw D5EvidenceHarnessError.processIdentityMismatch
        } catch {
            try cleanupSpawnPrecisely(pid: pid)
            throw D5EvidenceHarnessError.helperCleanupFailed
        }
    }

    static func normalizeSnapshotSpawnSources(
        input: Int32,
        writer: Int32,
        brokerSocket: Int32,
        duplicate: (Int32) -> Int32 = { fcntl($0, F_DUPFD_CLOEXEC, 204) }
    ) throws -> (input: Int32, writer: Int32, broker: Int32) {
        defer {
            close(writer)
            close(input)
        }
        guard input >= 0, writer >= 0, brokerSocket >= 0,
              Set([input, writer, brokerSocket]).count == 3 else {
            throw D5EvidenceHarnessError.invalidDescriptorOperation
        }
        var copies: [Int32] = []
        do {
            for source in [input, writer, brokerSocket] {
                let copy = duplicate(source)
                guard copy >= 204, !copies.contains(copy) else {
                    if copy >= 0 { close(copy) }
                    throw D5EvidenceHarnessError.filesystem(errno)
                }
                copies.append(copy)
            }
            return (copies[0], copies[1], copies[2])
        } catch {
            copies.forEach { close($0) }
            throw error
        }
    }

    fileprivate static func cleanupUnidentifiedSpawn(pid: Int32) throws {
        guard pid > 0, getpgid(pid) == pid else {
            throw D5EvidenceHarnessError.processIdentityMismatch
        }
        var descendants: [UpdateProcessIdentity] = []
        var pending = [pid]
        var seen = Set<Int32>([pid])
        while let parent = pending.popLast() {
            for child in ProcUtils.childPIDs(of: parent) where seen.insert(child).inserted {
                pending.append(child)
                if let identity = UpdateProcessIdentity.lookup(pid: child) {
                    descendants.append(identity)
                } else {
                    throw D5EvidenceHarnessError.processIdentityMismatch
                }
            }
        }
        for descendant in descendants.reversed() {
            guard UpdateProcessIdentity.lookup(pid: descendant.pid) == descendant else {
                throw D5EvidenceHarnessError.processIdentityMismatch
            }
            guard Darwin.kill(descendant.pid, SIGKILL) == 0 || errno == ESRCH else {
                throw D5EvidenceHarnessError.filesystem(errno)
            }
        }
        guard Darwin.kill(-pid, SIGKILL) == 0 || errno == ESRCH else {
            throw D5EvidenceHarnessError.filesystem(errno)
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while clock.now < deadline {
            var info = siginfo_t()
            let leaderWaitable = waitid(
                P_PID,
                id_t(bitPattern: pid),
                &info,
                WEXITED | WNOHANG | WNOWAIT
            ) == 0 && info.si_pid == pid
            let descendantsGone = descendants.allSatisfy {
                UpdateProcessIdentity.lookup(pid: $0.pid) == nil
            }
            if leaderWaitable, descendantsGone { break }
            usleep(10_000)
        }
        guard descendants.allSatisfy({ UpdateProcessIdentity.lookup(pid: $0.pid) == nil }) else {
            throw D5EvidenceHarnessError.processDidNotTerminate
        }
        var status: Int32 = 0
        guard waitpid(pid, &status, 0) == pid else {
            throw D5EvidenceHarnessError.filesystem(errno)
        }
        errno = 0
        guard Darwin.kill(-pid, 0) == -1, errno == ESRCH else {
            throw D5EvidenceHarnessError.processDidNotTerminate
        }
    }

    fileprivate static func cleanupSpawnPrecisely(pid: Int32) throws {
        for _ in 0..<2 {
            if spawnedProcessIsExactlyReaped(pid: pid) { return }
            do {
                try cleanupUnidentifiedSpawn(pid: pid)
            } catch {
                // Exact verification below decides whether cleanup completed.
            }
            if spawnedProcessIsExactlyReaped(pid: pid) { return }
        }
        throw D5EvidenceHarnessError.helperCleanupFailed
    }

    fileprivate static func cleanupSpawnPrecisely(
        _ process: D5EvidenceProcessGroupHelper
    ) throws {
        for _ in 0..<2 {
            if spawnedProcessIsExactlyReaped(pid: process.identity.pid) { return }
            do {
                try process.terminateAndReap()
            } catch {
                // Retry, then require an exact no-child/no-group observation.
            }
            if spawnedProcessIsExactlyReaped(pid: process.identity.pid) { return }
        }
        throw D5EvidenceHarnessError.helperCleanupFailed
    }

    private static func spawnedProcessIsExactlyReaped(pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        errno = 0
        guard Darwin.kill(-pid, 0) == -1, errno == ESRCH else { return false }
        var status: Int32 = 0
        errno = 0
        let waited = waitpid(pid, &status, WNOHANG)
        let childReaped = waited == pid || (waited == -1 && errno == ECHILD)
        return childReaped && UpdateProcessIdentity.lookup(pid: pid) == nil
    }

    func waitForExit(timeout: Duration) async throws -> Int32 {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        do {
            while clock.now < deadline {
                if try leaderExitedWithoutReaping() {
                    guard try groupDescendantPIDs().isEmpty else {
                        throw D5EvidenceHarnessError.helperDidNotExit
                    }
                    let status = try reapLeader(timeout: .seconds(1))
                    return Self.exitCode(status)
                }
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(10))
            }
            throw D5EvidenceHarnessError.helperDidNotExit
        } catch let primaryError {
            do {
                try terminateAndReap()
            } catch {
                throw D5EvidenceHarnessError.helperCleanupFailed
            }
            throw primaryError
        }
    }

    func terminate() {
        do {
            try terminateAndReap()
        } catch {
            recordCleanupFailure(error)
        }
    }

    func waitUntilExit() {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while clock.now < deadline {
            do {
                if try leaderExitedWithoutReaping(),
                   try groupDescendantPIDs().isEmpty {
                    _ = try reapLeader(timeout: .seconds(1))
                    return
                }
            } catch {
                recordCleanupFailure(error)
                return
            }
            usleep(10_000)
        }
        do {
            try terminateAndReap()
        } catch {
            recordCleanupFailure(error)
        }
    }

    func terminateAndReap() throws {
        if lock.withLock({ waitStatus != nil }) {
            return
        }
        let leaderExited = try leaderExitedWithoutReaping()
        let descendantsEmpty = try groupDescendantPIDs().isEmpty
        if !leaderExited || !descendantsEmpty {
            try signalGroup(SIGTERM, leaderExited: leaderExited)
            let clock = ContinuousClock()
            let termDeadline = clock.now.advanced(by: .milliseconds(250))
            while clock.now < termDeadline {
                if try leaderExitedWithoutReaping(),
                   try groupDescendantPIDs().isEmpty {
                    break
                }
                usleep(10_000)
            }
            let drainedAfterTerm = try leaderExitedWithoutReaping()
                && groupDescendantPIDs().isEmpty
            if !drainedAfterTerm {
                try signalGroup(
                    SIGKILL,
                    leaderExited: try leaderExitedWithoutReaping()
                )
            }
        }
        try waitForGroupDrain(timeout: .seconds(1))
        _ = try reapLeader(timeout: .seconds(1))
        guard lookupProcessIdentity(identity.pid) == nil else {
            throw D5EvidenceHarnessError.processDidNotTerminate
        }
    }

    private func signalGroup(_ signal: Int32, leaderExited: Bool) throws {
        guard !lock.withLock({ waitStatus != nil }) else {
            throw D5EvidenceHarnessError.processIdentityMismatch
        }
        if leaderExited {
            guard try leaderExitedWithoutReaping() else {
                throw D5EvidenceHarnessError.processIdentityMismatch
            }
        } else {
            let observedIdentity = lookupProcessIdentity(identity.pid)
            guard (observedIdentity == nil || observedIdentity == identity),
                  try !leaderExitedWithoutReaping(),
                  getpgid(identity.pid) == processGroupID else {
                throw D5EvidenceHarnessError.processIdentityMismatch
            }
        }
        try observeCleanup(.beforeGroupSignal(signal, leaderPID: identity.pid))
        guard Darwin.kill(-processGroupID, signal) == 0 || errno == ESRCH else {
            throw D5EvidenceHarnessError.filesystem(errno)
        }
    }

    private func groupProcessPIDs() throws -> [Int32] {
        let probe = proc_listpids(
            UInt32(PROC_PGRP_ONLY),
            UInt32(bitPattern: processGroupID),
            nil,
            0
        )
        if probe == 0 { return [] }
        guard probe > 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        let stride = MemoryLayout<Int32>.stride
        var pids = [Int32](repeating: 0, count: Int(probe) / stride + 8)
        let byteCapacity = Int32(pids.count * stride)
        let written = pids.withUnsafeMutableBufferPointer { buffer in
            proc_listpids(
                UInt32(PROC_PGRP_ONLY),
                UInt32(bitPattern: processGroupID),
                buffer.baseAddress,
                byteCapacity
            )
        }
        guard written >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        return Array(pids.prefix(Int(written) / stride)).filter { $0 > 0 }
    }

    private func groupDescendantPIDs() throws -> [Int32] {
        try groupProcessPIDs().filter { $0 != identity.pid }
    }

    private func waitForGroupDrain(timeout: Duration) throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if try leaderExitedWithoutReaping(),
               try groupDescendantPIDs().isEmpty {
                return
            }
            usleep(10_000)
        }
        throw D5EvidenceHarnessError.processDidNotTerminate
    }

    private func reapLeader(timeout: Duration) throws -> Int32 {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if let status = try reapLeaderIfExited() { return status }
            usleep(10_000)
        }
        throw D5EvidenceHarnessError.processDidNotTerminate
    }

    private func recordCleanupFailure(_ error: Error) {
        lock.withLock {
            if cleanupFailure == nil { cleanupFailure = error }
        }
    }

    fileprivate func takeRecordedCleanupFailure() -> Error? {
        lock.withLock {
            defer { cleanupFailure = nil }
            return cleanupFailure
        }
    }

    private func leaderExitedWithoutReaping() throws -> Bool {
        if lock.withLock({ waitStatus != nil }) { return true }
        var info = siginfo_t()
        let result = waitid(
            P_PID,
            id_t(bitPattern: identity.pid),
            &info,
            WEXITED | WNOHANG | WNOWAIT
        )
        if result == 0 { return info.si_pid == identity.pid }
        if errno == EINTR { return false }
        throw D5EvidenceHarnessError.filesystem(errno)
    }

    private func reapLeaderIfExited() throws -> Int32? {
        try lock.withLock {
            if let waitStatus { return waitStatus }
            try observeCleanup(.beforeLeaderReap(identity.pid))
            var status: Int32 = 0
            let result = waitpid(identity.pid, &status, WNOHANG)
            if result == identity.pid {
                waitStatus = status
                return status
            }
            if result == 0 { return nil }
            if result < 0, errno == EINTR { return nil }
            throw D5EvidenceHarnessError.filesystem(errno)
        }
    }

    private static func exitCode(_ status: Int32) -> Int32 {
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }
}

private final class D5ExactSleepProcess {
    let process: Process
    let identity: UpdateProcessIdentity
    private var reaped = false

    private init(process: Process, identity: UpdateProcessIdentity) {
        self.process = process
        self.identity = identity
    }

    static func spawn() throws -> D5ExactSleepProcess {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["60"]
        try process.run()
        for _ in 0..<100 {
            if let identity = UpdateProcessIdentity.lookup(pid: process.processIdentifier) {
                return D5ExactSleepProcess(process: process, identity: identity)
            }
            usleep(10_000)
        }
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        throw D5EvidenceHarnessError.processIdentityMismatch
    }

    func terminateAndReap() throws {
        guard !reaped,
              UpdateProcessIdentity.lookup(pid: identity.pid) == identity else {
            throw D5EvidenceHarnessError.processIdentityMismatch
        }
        process.terminate()
        process.waitUntilExit()
        reaped = true
        guard UpdateProcessIdentity.lookup(pid: identity.pid) == nil else {
            throw D5EvidenceHarnessError.processDidNotTerminate
        }
    }

    func killAndReapIfNeeded() {
        guard !reaped else { return }
        if process.isRunning,
           UpdateProcessIdentity.lookup(pid: identity.pid) == identity {
            _ = Darwin.kill(identity.pid, SIGKILL)
        }
        process.waitUntilExit()
        reaped = true
    }
}

private let d5UnownedSentinelUUID = UUID(
    uuidString: "00000000-0000-4000-8000-000000000005"
)!

enum D5EvidenceScenarioFiles {
    private static let maximumEvidenceFileBytes = 1_048_576

    static func observation(
        archiveURL: URL,
        expectedPhase: UpdateTransactionPhase,
        stagedAppURL: URL?
    ) throws -> D5InterruptedObservation {
        guard expectedPhase == .downloading || expectedPhase == .staging else {
            throw D5EvidenceHarnessError.invalidManifest
        }
        let transactionRoot = archiveURL.deletingLastPathComponent()
        guard let transactionID = UUID(uuidString: transactionRoot.lastPathComponent),
              transactionID.uuidString == transactionRoot.lastPathComponent else {
            throw D5EvidenceHarnessError.invalidTransactionRoot
        }
        let updatesRoot = transactionRoot.deletingLastPathComponent()
        let updatesDescriptor = updatesRoot.path.withCString {
            open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard updatesDescriptor >= 0 else {
            throw D5EvidenceHarnessError.filesystem(errno)
        }
        defer { close(updatesDescriptor) }
        try requireOwnedDirectory(updatesDescriptor)

        let openedRoot = try openOwnedDirectory(
            parent: updatesDescriptor,
            name: transactionID.uuidString
        )
        defer { close(openedRoot.descriptor) }

        let lock = try openOwnedDirectory(parent: updatesDescriptor, name: ".transaction-lock")
        defer { close(lock.descriptor) }
        let manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: readRegularFile(parent: lock.descriptor, name: "manifest.json")
        )

        let expectedArchiveURL = transactionRoot.appendingPathComponent("update.zip")
        let expectedStagingRoot = transactionRoot.appendingPathComponent("Staging", isDirectory: true)
        guard manifest.quarantineRecords.count == 1,
              let ownershipRecord = manifest.quarantineRecords.first,
              ownershipRecord.originalRelativeName == transactionID.uuidString,
              ownershipRecord.device == openedRoot.identity.device,
              ownershipRecord.inode == openedRoot.identity.inode,
              manifest.transactionRootIdentity == nil
                || manifest.transactionRootIdentity == openedRoot.identity,
              manifest.downloadRoot.standardizedFileURL == transactionRoot.standardizedFileURL,
              manifest.archiveURL.standardizedFileURL == expectedArchiveURL.standardizedFileURL,
              manifest.stagingRoot.standardizedFileURL == expectedStagingRoot.standardizedFileURL,
              archiveURL.standardizedFileURL == expectedArchiveURL.standardizedFileURL else {
            throw D5EvidenceHarnessError.invalidManifest
        }
        let transactionRoots = try canonicalTransactionRoots(in: updatesDescriptor)
        guard manifest.transactionID == transactionID,
              manifest.phase == expectedPhase,
              transactionRoots == [transactionID.uuidString] else {
            throw D5EvidenceHarnessError.invalidManifest
        }

        let partialBytes: Data
        switch expectedPhase {
        case .downloading:
            guard stagedAppURL == nil else {
                throw D5EvidenceHarnessError.invalidManifest
            }
            partialBytes = try readRegularFile(parent: openedRoot.descriptor, name: "update.zip")
        case .staging:
            let expectedAppURL = expectedStagingRoot.appendingPathComponent("Nusto.app", isDirectory: true)
            guard stagedAppURL?.standardizedFileURL == expectedAppURL.standardizedFileURL else {
                throw D5EvidenceHarnessError.invalidManifest
            }
            let staging = try openOwnedDirectory(parent: openedRoot.descriptor, name: "Staging")
            defer { close(staging.descriptor) }
            guard manifest.stagingRootIdentity == nil
                    || manifest.stagingRootIdentity == staging.identity else {
                throw D5EvidenceHarnessError.invalidManifest
            }
            let app = try openOwnedDirectory(parent: staging.descriptor, name: "Nusto.app")
            defer { close(app.descriptor) }
            guard manifest.stagedAppIdentity == nil
                    || manifest.stagedAppIdentity == app.identity else {
                throw D5EvidenceHarnessError.invalidManifest
            }
            let contents = try openOwnedDirectory(parent: app.descriptor, name: "Contents")
            defer { close(contents.descriptor) }
            partialBytes = try readRegularFile(parent: contents.descriptor, name: "partial.bin")
        default:
            throw D5EvidenceHarnessError.invalidManifest
        }

        return D5InterruptedObservation(
            transactionID: transactionID,
            phase: manifest.phase,
            archiveURL: archiveURL,
            stagedAppURL: stagedAppURL,
            partialBytes: partialBytes,
            transactionCount: transactionRoots.count,
            ownershipRecord: ownershipRecord
        )
    }

    private static func canonicalTransactionRoots(in updatesDescriptor: Int32) throws -> [String] {
        let duplicate = fcntl(updatesDescriptor, F_DUPFD_CLOEXEC, 0)
        guard duplicate >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        guard let directory = fdopendir(duplicate) else {
            let code = errno
            close(duplicate)
            throw D5EvidenceHarnessError.filesystem(code)
        }
        defer { closedir(directory) }

        var names: [String] = []
        errno = 0
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            errno = 0
            // The fixed unowned sentinel deliberately uses a UUID-shaped name but is not
            // a production transaction root, so it is excluded from this transaction count.
            guard UUID(uuidString: name)?.uuidString == name,
                  name != d5UnownedSentinelUUID.uuidString else {
                continue
            }
            var metadata = stat()
            guard name.withCString({
                fstatat(updatesDescriptor, $0, &metadata, AT_SYMLINK_NOFOLLOW)
            }) == 0,
                  (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
                  metadata.st_uid == getuid() else {
                throw D5EvidenceHarnessError.invalidManifest
            }
            names.append(name)
        }
        guard errno == 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        return names.sorted()
    }

    private static func openOwnedDirectory(
        parent: Int32,
        name: String
    ) throws -> (descriptor: Int32, identity: UpdateFilesystemIdentity) {
        let descriptor = name.withCString {
            openat(parent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        do {
            var descriptorMetadata = stat()
            var pathMetadata = stat()
            guard fstat(descriptor, &descriptorMetadata) == 0,
                  name.withCString({
                    fstatat(parent, $0, &pathMetadata, AT_SYMLINK_NOFOLLOW)
                  }) == 0,
                  (descriptorMetadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
                  descriptorMetadata.st_uid == getuid(),
                  descriptorMetadata.st_dev == pathMetadata.st_dev,
                  descriptorMetadata.st_ino == pathMetadata.st_ino else {
                throw D5EvidenceHarnessError.invalidManifest
            }
            return (
                descriptor,
                UpdateFilesystemIdentity(
                    device: UInt64(bitPattern: Int64(descriptorMetadata.st_dev)),
                    inode: UInt64(descriptorMetadata.st_ino)
                )
            )
        } catch {
            close(descriptor)
            throw error
        }
    }

    private static func requireOwnedDirectory(_ descriptor: Int32) throws {
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              metadata.st_uid == getuid() else {
            throw D5EvidenceHarnessError.invalidManifest
        }
    }

    private static func readRegularFile(parent: Int32, name: String) throws -> Data {
        let descriptor = name.withCString {
            openat(parent, $0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        defer { close(descriptor) }

        var descriptorMetadata = stat()
        var pathMetadata = stat()
        guard fstat(descriptor, &descriptorMetadata) == 0,
              name.withCString({
                fstatat(parent, $0, &pathMetadata, AT_SYMLINK_NOFOLLOW)
              }) == 0,
              descriptorMetadata.st_dev == pathMetadata.st_dev,
              descriptorMetadata.st_ino == pathMetadata.st_ino,
              (descriptorMetadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              descriptorMetadata.st_uid == getuid(),
              descriptorMetadata.st_size >= 0,
              descriptorMetadata.st_size <= maximumEvidenceFileBytes else {
            throw D5EvidenceHarnessError.invalidManifest
        }

        var data = Data(count: Int(descriptorMetadata.st_size))
        let expectedCount = data.count
        var offset = 0
        while offset < expectedCount {
            let count = data.withUnsafeMutableBytes { bytes in
                pread(
                    descriptor,
                    bytes.baseAddress!.advanced(by: offset),
                    expectedCount - offset,
                    off_t(offset)
                )
            }
            if count > 0 { offset += count; continue }
            if count < 0, errno == EINTR { continue }
            throw D5EvidenceHarnessError.filesystem(count == 0 ? EIO : errno)
        }
        var finalMetadata = stat()
        guard fstat(descriptor, &finalMetadata) == 0,
              finalMetadata.st_dev == descriptorMetadata.st_dev,
              finalMetadata.st_ino == descriptorMetadata.st_ino,
              finalMetadata.st_size == descriptorMetadata.st_size else {
            throw D5EvidenceHarnessError.invalidManifest
        }
        return data
    }

    static func writeExclusive(_ data: Data, to url: URL) throws {
        let descriptor = url.path.withCString {
            open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(S_IRUSR | S_IWUSR))
        }
        guard descriptor >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        defer { close(descriptor) }
        var offset = 0
        while offset < data.count {
            let count = data.withUnsafeBytes { bytes in
                write(descriptor, bytes.baseAddress!.advanced(by: offset), data.count - offset)
            }
            if count > 0 { offset += count; continue }
            if count < 0, errno == EINTR { continue }
            throw D5EvidenceHarnessError.filesystem(errno)
        }
        guard fsync(descriptor) == 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
    }
}

enum D5ManagedResidualScanEvent: Equatable {
    case directoryEnumerated(String)
    case regularFileOpened(String)
}

enum D5ManagedResidualScanner {
    private struct Budget {
        var entries = 0
        var regularBytes: Int64 = 0

        mutating func recordEntry() throws {
            guard entries < 4_096 else { throw D5EvidenceHarnessError.invalidResidualTree }
            entries += 1
        }

        mutating func recordRegularFile(bytes: Int64) throws {
            guard bytes >= 0, regularBytes <= 1_073_741_824 - bytes else {
                throw D5EvidenceHarnessError.invalidResidualTree
            }
            regularBytes += bytes
        }
    }

    static func measure(
        configuration: D5EvidenceConfiguration,
        observe: (D5ManagedResidualScanEvent) throws -> Void = { _ in }
    ) throws -> D5EvidenceResult.ResidualInventory {
        try configuration.withRunRootFileDescriptor { runRoot in
            let root = try openDirectory(parent: runRoot, name: "Updates")
            defer { close(root) }
            var values = Dictionary(
                uniqueKeysWithValues: D5EvidenceResult.ResidualClass.allCases.map {
                    ($0, D5EvidenceResult.ResidualMeasurement(count: 0, bytes: 0))
                }
            )
            var budget = Budget()
            let rootNames = try childNames(root)
            try observe(.directoryEnumerated("Updates"))
            for name in rootNames {
                if let residualClass = classifyRoot(name) {
                    try add(
                        residualClass,
                        parent: root,
                        name: name,
                        relativePath: "Updates/\(name)",
                        depth: 1,
                        values: &values,
                        budget: &budget,
                        observe: observe
                    )
                } else if name == ".Trash" {
                    let trash = try openDirectory(parent: root, name: name)
                    defer { close(trash) }
                    let trashNames = try childNames(trash)
                    try observe(.directoryEnumerated("Updates/.Trash"))
                    for child in trashNames {
                        try add(
                            .quarantine,
                            parent: trash,
                            name: child,
                            relativePath: "Updates/.Trash/\(child)",
                            depth: 2,
                            values: &values,
                            budget: &budget,
                            observe: observe
                        )
                    }
                    guard try childNames(trash) == trashNames else {
                        throw D5EvidenceHarnessError.invalidResidualTree
                    }
                    try requireCurrentDirectory(parent: root, name: name, descriptor: trash)
                } else if canonicalUUID(name) {
                    let transaction = try openDirectory(parent: root, name: name)
                    defer { close(transaction) }
                    let transactionPath = "Updates/\(name)"
                    let transactionNames = try childNames(transaction)
                    try observe(.directoryEnumerated(transactionPath))
                    for child in transactionNames {
                        let residualClass: D5EvidenceResult.ResidualClass?
                        switch child {
                        case "update.zip": residualClass = .archive
                        case "Staging": residualClass = .staging
                        case "install.zsh": residualClass = .installerScript
                        default:
                            residualClass = child.hasPrefix(".nusto-update-quarantine-")
                                ? .quarantine
                                : nil
                        }
                        if let residualClass {
                            try add(
                                residualClass,
                                parent: transaction,
                                name: child,
                                relativePath: "\(transactionPath)/\(child)",
                                depth: 2,
                                values: &values,
                                budget: &budget,
                                observe: observe
                            )
                        }
                    }
                    guard try childNames(transaction) == transactionNames else {
                        throw D5EvidenceHarnessError.invalidResidualTree
                    }
                    try requireCurrentDirectory(parent: root, name: name, descriptor: transaction)
                }
            }
            guard try childNames(root) == rootNames else {
                throw D5EvidenceHarnessError.invalidResidualTree
            }
            try requireCurrentDirectory(parent: runRoot, name: "Updates", descriptor: root)
            let current = "Current".withCString {
                openat(runRoot, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            if current >= 0 {
                defer { close(current) }
                let currentNames = try childNames(current)
                try observe(.directoryEnumerated("Current"))
                for name in currentNames where name.hasPrefix(".nusto-update-quarantine-") {
                    try add(
                        .quarantine,
                        parent: current,
                        name: name,
                        relativePath: "Current/\(name)",
                        depth: 1,
                        values: &values,
                        budget: &budget,
                        observe: observe
                    )
                }
                guard try childNames(current) == currentNames else {
                    throw D5EvidenceHarnessError.invalidResidualTree
                }
                try requireCurrentDirectory(parent: runRoot, name: "Current", descriptor: current)
            } else if errno != ENOENT {
                throw D5EvidenceHarnessError.filesystem(errno)
            }
            return .init(values)
        }
    }

    private static func classifyRoot(
        _ name: String
    ) -> D5EvidenceResult.ResidualClass? {
        if name == ".transaction-lock" { return .canonicalLock }
        if canonicalPrefixedUUID(name, prefix: ".transaction-retired-") { return .retiredLock }
        if canonicalPrefixedUUID(name, prefix: ".transaction-candidate-") { return .candidateLock }
        if name.hasPrefix(".nusto-update-quarantine-")
            || name.hasPrefix(".transaction-candidates.quarantine-") {
            return .quarantine
        }
        if name == ".transaction-candidates.json"
            || name == ".transaction-candidates.json.tmp"
            || name == ".transaction-candidates.capture.json"
            || name.hasPrefix(".transaction-candidates.capture.tmp-")
            || name.hasPrefix(".transaction-candidates.tmp-") {
            return .candidateLock
        }
        if name == ".update-finalization.json" || name == ".update-finalization.json.tmp" {
            return .finalizationJournal
        }
        if name == ".legacy-update-sweep.json" || name == ".legacy-update-sweep.json.tmp" {
            return .legacyJournal
        }
        return nil
    }

    private static func add(
        _ residualClass: D5EvidenceResult.ResidualClass,
        parent: Int32,
        name: String,
        relativePath: String,
        depth: Int,
        values: inout [D5EvidenceResult.ResidualClass: D5EvidenceResult.ResidualMeasurement],
        budget: inout Budget,
        observe: (D5ManagedResidualScanEvent) throws -> Void
    ) throws {
        let bytes = try recursiveRegularBytes(
            parent: parent,
            name: name,
            relativePath: relativePath,
            depth: depth,
            budget: &budget,
            observe: observe
        )
        let old = values[residualClass]!
        values[residualClass] = .init(count: old.count + 1, bytes: old.bytes + bytes)
    }

    private static func recursiveRegularBytes(
        parent: Int32,
        name: String,
        relativePath: String,
        depth: Int,
        budget: inout Budget,
        observe: (D5ManagedResidualScanEvent) throws -> Void
    ) throws -> Int64 {
        guard depth <= 32 else { throw D5EvidenceHarnessError.invalidResidualTree }
        var metadata = stat()
        guard name.withCString({ fstatat(parent, $0, &metadata, AT_SYMLINK_NOFOLLOW) }) == 0,
              metadata.st_uid == getuid() else {
            throw D5EvidenceHarnessError.invalidResidualTree
        }
        try budget.recordEntry()
        switch metadata.st_mode & mode_t(S_IFMT) {
        case mode_t(S_IFREG):
            return try boundRegularFileBytes(
                parent: parent,
                name: name,
                relativePath: relativePath,
                expected: metadata,
                budget: &budget,
                observe: observe
            )
        case mode_t(S_IFDIR):
            let directory = try openDirectory(parent: parent, name: name, expected: metadata)
            defer { close(directory) }
            let names = try childNames(directory)
            try observe(.directoryEnumerated(relativePath))
            let bytes = try names.reduce(into: Int64(0)) { total, child in
                total += try recursiveRegularBytes(
                    parent: directory,
                    name: child,
                    relativePath: "\(relativePath)/\(child)",
                    depth: depth + 1,
                    budget: &budget,
                    observe: observe
                )
            }
            guard try childNames(directory) == names else {
                throw D5EvidenceHarnessError.invalidResidualTree
            }
            try requireCurrentDirectory(parent: parent, name: name, descriptor: directory)
            return bytes
        default:
            throw D5EvidenceHarnessError.invalidResidualTree
        }
    }

    private static func boundRegularFileBytes(
        parent: Int32,
        name: String,
        relativePath: String,
        expected: stat,
        budget: inout Budget,
        observe: (D5ManagedResidualScanEvent) throws -> Void
    ) throws -> Int64 {
        let descriptor = name.withCString {
            openat(parent, $0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw D5EvidenceHarnessError.invalidResidualTree }
        defer { close(descriptor) }
        var opened = stat()
        var current = stat()
        guard fstat(descriptor, &opened) == 0 else {
            throw D5EvidenceHarnessError.invalidResidualTree
        }
        try observe(.regularFileOpened(relativePath))
        guard
              name.withCString({ fstatat(parent, $0, &current, AT_SYMLINK_NOFOLLOW) }) == 0,
              sameEntry(opened, expected),
              sameEntry(opened, current),
              opened.st_size == expected.st_size,
              opened.st_size >= 0 else {
            throw D5EvidenceHarnessError.invalidResidualTree
        }
        let bytes = Int64(opened.st_size)
        try budget.recordRegularFile(bytes: bytes)
        var final = stat()
        guard fstat(descriptor, &final) == 0,
              sameEntry(opened, final),
              final.st_size == opened.st_size,
              name.withCString({ fstatat(parent, $0, &current, AT_SYMLINK_NOFOLLOW) }) == 0,
              sameEntry(opened, current),
              current.st_size == opened.st_size else {
            throw D5EvidenceHarnessError.invalidResidualTree
        }
        return bytes
    }

    private static func openDirectory(
        parent: Int32,
        name: String,
        expected suppliedExpected: stat? = nil
    ) throws -> Int32 {
        var discovered = stat()
        guard name.withCString({ fstatat(parent, $0, &discovered, AT_SYMLINK_NOFOLLOW) }) == 0 else {
            throw D5EvidenceHarnessError.invalidResidualTree
        }
        let expected = suppliedExpected ?? discovered
        guard sameEntry(discovered, expected),
              (expected.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              expected.st_uid == getuid() else {
            throw D5EvidenceHarnessError.invalidResidualTree
        }
        let descriptor = name.withCString {
            openat(parent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw D5EvidenceHarnessError.invalidResidualTree }
        do {
            var opened = stat()
            guard fstat(descriptor, &opened) == 0,
                  sameEntry(opened, expected) else {
                throw D5EvidenceHarnessError.invalidResidualTree
            }
            try requireCurrentDirectory(parent: parent, name: name, descriptor: descriptor)
            return descriptor
        } catch {
            close(descriptor)
            throw error
        }
    }

    private static func requireCurrentDirectory(
        parent: Int32,
        name: String,
        descriptor: Int32
    ) throws {
        var opened = stat()
        var current = stat()
        guard fstat(descriptor, &opened) == 0,
              name.withCString({ fstatat(parent, $0, &current, AT_SYMLINK_NOFOLLOW) }) == 0,
              sameEntry(opened, current),
              (opened.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              opened.st_uid == getuid() else {
            throw D5EvidenceHarnessError.invalidResidualTree
        }
    }

    private static func sameEntry(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev
            && lhs.st_ino == rhs.st_ino
            && (lhs.st_mode & mode_t(S_IFMT)) == (rhs.st_mode & mode_t(S_IFMT))
            && lhs.st_uid == rhs.st_uid
    }

    fileprivate static func childNames(_ descriptor: Int32) throws -> [String] {
        let duplicate = openat(
            descriptor,
            ".",
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        guard duplicate >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        guard let directory = fdopendir(duplicate) else {
            let code = errno
            close(duplicate)
            throw D5EvidenceHarnessError.filesystem(code)
        }
        defer { closedir(directory) }
        var names: [String] = []
        errno = 0
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            errno = 0
            if name != "." && name != ".." {
                guard names.count < 4_096 else {
                    throw D5EvidenceHarnessError.invalidResidualTree
                }
                names.append(name)
            }
        }
        guard errno == 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        return names.sorted()
    }

    private static func canonicalUUID(_ value: String) -> Bool {
        UUID(uuidString: value)?.uuidString == value
    }

    private static func canonicalPrefixedUUID(_ value: String, prefix: String) -> Bool {
        value.hasPrefix(prefix) && canonicalUUID(String(value.dropFirst(prefix.count)))
    }
}

enum D5EvidenceHarness {
    static let successExitStatus: Int32 = 0
    static let scenarioFailureExitStatus: Int32 = 70
    static let publicationFailureExitStatus: Int32 = 74
    static func unownedSentinelRoot(configuration: D5EvidenceConfiguration) -> URL {
        configuration.updatesRoot.appendingPathComponent(d5UnownedSentinelUUID.uuidString, isDirectory: true)
    }

    static func seedInterruptedSentinels(
        configuration: D5EvidenceConfiguration
    ) throws -> [String: String] {
        try configuration.requireCurrentAuthority()
        let hashes = try configuration.withRunRootFileDescriptor { runRoot in
            let workspace = try D5EvidenceDescriptorDirectory.open(parent: runRoot, name: "Workspace")
            let settings = try D5EvidenceDescriptorDirectory.open(parent: runRoot, name: "Settings")
            let updates = try D5EvidenceDescriptorDirectory.open(parent: runRoot, name: "Updates")
            let unowned = try D5EvidenceDescriptorDirectory.create(
                parent: updates.rawValue,
                name: d5UnownedSentinelUUID.uuidString
            )
            return try [
                "workspace/sentinel.bin": workspace.writeAndHash(
                    name: "sentinel.bin",
                    data: Data("nusto-d5-workspace-sentinel\n".utf8)
                ),
                "settings/sentinel.bin": settings.writeAndHash(
                    name: "sentinel.bin",
                    data: Data("nusto-d5-settings-sentinel\n".utf8)
                ),
                "updates/unowned/sentinel.bin": unowned.writeAndHash(
                    name: "sentinel.bin",
                    data: Data("nusto-d5-unowned-update-sentinel\n".utf8)
                ),
            ]
        }
        try configuration.requireCurrentAuthority()
        return hashes
    }

    @MainActor
    static func runSuccessfulInstall(
        configuration: D5EvidenceConfiguration,
        app: D5EvidenceResult.AppIdentity,
        sourceAppURL: URL,
        timeout: Duration = .seconds(60),
        launcher suppliedLauncher: D5RecordingZshInstallLauncher? = nil,
        afterHelperLaunch: @escaping @MainActor (
            D5RecordingZshInstallLauncher
        ) async throws -> Void = { _ in }
    ) async throws -> D5EvidenceResult {
        try configuration.requireCurrentAuthority()
        guard configuration.scenario == .successfulInstall,
              configuration.role == .install else {
            throw D5EvidenceHarnessError.invalidConfiguration
        }
        try requireActualApp(configuration: configuration, app: app)
        let expectedExecutable = sourceAppURL.appendingPathComponent("Contents/MacOS/Nusto").path
        let allowedRoot = configuration.runRoot.deletingLastPathComponent().deletingLastPathComponent()
        guard app.executablePath == expectedExecutable,
              isContained(sourceAppURL, below: allowedRoot) else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourcePath
        }
        let sourceBinding = try D5EvidenceSourceAppBinding(sourceAppURL)
        try sourceBinding.requireCurrent()

        let currentParent = configuration.runRoot.appendingPathComponent("Current", isDirectory: true)
        let destinationBinding = try configuration.withRunRootFileDescriptor { runRoot in
            let current = try D5EvidenceDescriptorDirectory.create(
                parent: runRoot,
                name: "Current"
            )
            var runRootInfo = stat()
            guard fstat(runRoot, &runRootInfo) == 0 else {
                throw D5EvidenceHarnessError.filesystem(errno)
            }
            return (
                current,
                UpdateFilesystemIdentity(
                    device: UInt64(bitPattern: Int64(runRootInfo.st_dev)),
                    inode: UInt64(runRootInfo.st_ino)
                )
            )
        }
        let currentAppURL = currentParent.appendingPathComponent("Nusto.app", isDirectory: true)
        try requireIsolatedInstallPath(currentAppURL, configuration: configuration)
        try configuration.withRunRootFileDescriptor {
            try destinationBinding.0.requireCurrent(parent: $0, name: "Current")
        }
        try sourceBinding.requireCurrent()
        try sourceBinding.copyApp(to: destinationBinding.0.rawValue, name: "Nusto.app")
        try sourceBinding.requireCurrent()
        try configuration.withRunRootFileDescriptor {
            try destinationBinding.0.requireCurrent(parent: $0, name: "Current")
        }
        try configuration.requireCurrentAuthority()

        let dummy = try D5ExactSleepProcess.spawn()
        defer { dummy.killAndReapIfNeeded() }
        let launcher = suppliedLauncher ?? D5RecordingZshInstallLauncher()
        try configuration.withRunRootFileDescriptor { runRoot in
            let updates = try D5EvidenceDescriptorDirectory.open(parent: runRoot, name: "Updates")
            try launcher.configureFilesystemAuthority(
                currentDescriptor: destinationBinding.0.rawValue,
                updatesDescriptor: updates.rawValue,
                brokerExecutableURL: try Self.currentEvidenceExecutableURL()
            )
        }
        do {
        var appTerminationRequested = false
        let installer = HelperScriptUpdateInstaller(
            currentAppURLProvider: { currentAppURL },
            processIDProvider: { dummy.identity.pid },
            processLauncher: launcher,
            appTerminator: { appTerminationRequested = true },
            openExecutableURL: URL(fileURLWithPath: "/usr/bin/true"),
            moveExecutableURL: URL(fileURLWithPath: "/bin/mv"),
            parentIdentityAssertionsProvider: { context in
                guard let ownership = context.manifest.quarantineRecords.first(where: {
                    $0.originalRelativeName == context.manifest.transactionID.uuidString
                }) else { return nil }
                return InstallScriptParentIdentityAssertions(
                    currentRootURL: configuration.runRoot,
                    currentRootIdentity: destinationBinding.1,
                    currentParentURL: currentParent,
                    currentParentIdentity: destinationBinding.0.identity,
                    updatesRootURL: configuration.updatesRoot,
                    updatesRootIdentity: context.updatesRootIdentity,
                    stagingParentURL: context.manifest.downloadRoot,
                    stagingParentIdentity: UpdateFilesystemIdentity(
                        device: ownership.device,
                        inode: ownership.inode
                    )
                )
            },
            descriptorOperations: InstallScriptDescriptorOperations()
        )
        let environment = try D5EvidenceControllerEnvironment(
            configuration: configuration,
            ownerIdentity: app.processIdentity,
            downloader: D5DeterministicDownloader(),
            extractor: D5CopyingExtractor(
                configuration: configuration,
                sourceBinding: sourceBinding
            ),
            installer: installer
        )
        let controller = UpdateController(environment: environment)
        await controller.processHeartbeatUpdate(D5EvidenceControllerEnvironment.updateFixture)
        guard case .readyToInstall(let ready) = controller.state else {
            throw D5EvidenceHarnessError.installDidNotBecomeReady
        }
        try requireIsolatedInstallPath(ready.stagedAppURL, configuration: configuration)
        let manifestURL = configuration.updatesRoot
            .appendingPathComponent(".transaction-lock/manifest.json")
        let manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: manifestURL)
        )
        try requireIsolatedInstallPath(manifest.installerScriptURL, configuration: configuration)
        guard manifest.stagingRoot.appendingPathComponent("Nusto.app", isDirectory: true)
                .standardizedFileURL == ready.stagedAppURL.standardizedFileURL,
              try canonicalTransactionCount(configuration: configuration) == 1 else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallManifest
        }

        controller.installReadyUpdate()
        try await waitUntil(timeout: timeout) {
            launcher.launchFailure != nil
                || (appTerminationRequested && launcher.launchedScriptURL != nil)
        }
        if let launchFailure = launcher.launchFailure { throw launchFailure }
        guard launcher.launchedScriptURL?.standardizedFileURL
                == manifest.installerScriptURL.standardizedFileURL,
              launcher.helperIdentity != nil else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallHandoff
        }
        try await afterHelperLaunch(launcher)
        try dummy.terminateAndReap()
        let helperExitStatus = try await launcher.waitForExit(timeout: timeout)
        guard helperExitStatus == 0,
              let helperIdentity = launcher.helperIdentity,
              UpdateProcessIdentity.lookup(pid: helperIdentity.pid) == nil,
              let brokerIdentity = launcher.brokerIdentity,
              launcher.brokerExitStatus == 0,
              UpdateProcessIdentity.lookup(pid: brokerIdentity.pid) == nil else {
            throw D5EvidenceHarnessError.helperFailed
        }

        let store = try UpdateArtifactStore(root: configuration.updatesRoot)
        let coordinator = try UpdateTransactionCoordinator(
            root: configuration.updatesRoot,
            ownerIdentity: app.processIdentity,
            identityChecker: LiveUpdateProcessIdentityChecker()
        )
        let recovery = try await coordinator.recoverAtStartup(
            currentVersion: evidenceVersion,
            artifactStore: store,
            instanceChecker: D5ExactCurrentInstanceChecker()
        )
        guard recovery.disposition == .recovered else {
            throw D5EvidenceHarnessError.recoveryDidNotComplete
        }
        try launcher.requireSuccessfulInstallPostconditions(
            transactionID: manifest.transactionID
        )
        let residuals = try D5ManagedResidualScanner.measure(configuration: configuration)
        guard residuals.all.count == D5EvidenceResult.ResidualClass.allCases.count,
              residuals.all.values.allSatisfy({ $0.count == 0 && $0.bytes == 0 }) else {
            let summary = residuals.all
                .sorted { $0.key.rawValue < $1.key.rawValue }
                .map { "\($0.key.rawValue)=\($0.value.count):\($0.value.bytes)" }
                .joined(separator: ",")
            throw D5EvidenceHarnessError.successfulInstallResidual(summary)
        }
        try configuration.requireCurrentAuthority()
        let result = makeResult(
            configuration: configuration,
            app: app,
            status: .success,
            transactionID: manifest.transactionID,
            targetProcessIdentity: dummy.identity,
            helperProcessIdentity: helperIdentity,
            helperExitStatus: helperExitStatus,
            brokerProcessIdentity: brokerIdentity,
            brokerExitStatus: launcher.brokerExitStatus,
            observedPhase: .installing,
            transactionCount: 1,
            finalizedObjects: recovery.finalizedObjects,
            disposition: .installed,
            residuals: residuals,
            isolation: .init(
                rootValidated: true,
                bundleIdentifierValidated: true,
                updatesRootIsolated: true,
                defaultUpdatesResolverUnused: true,
                applicationsDirectoryUntouched: true,
                userApplicationSupportUntouched: true,
                currentAppBelowRunRoot: true,
                stagedAppBelowRunRoot: true,
                relaunchExecutableInjected: true
            )
        )
        try launcher.terminateAndReapIfNeeded()
        return result
        } catch let primaryError {
            do {
                try launcher.terminateAndReapIfNeeded()
            } catch {
                throw D5EvidenceHarnessError.helperCleanupFailed
            }
            throw primaryError
        }
    }

    @MainActor
    private static func waitUntil(
        timeout: Duration,
        predicate: @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            try Task.checkCancellation()
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw D5EvidenceHarnessError.helperDidNotExit
    }

    private static func currentEvidenceExecutableURL() throws -> URL {
        guard let executable = Bundle.main.executableURL else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallHandoff
        }
        return executable
    }

    private static func requireIsolatedInstallPath(
        _ url: URL,
        configuration: D5EvidenceConfiguration
    ) throws {
        let applications = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let userSupport = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        let belowRunRoot = isContained(url, below: configuration.runRoot)
        let belowApplications = isContained(url, below: applications)
        let belowUserSupport = isContained(url, below: userSupport)
        guard belowRunRoot, !belowApplications, !belowUserSupport else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallPath(url.path)
        }
    }

    private static func isContained(_ url: URL, below root: URL) -> Bool {
        guard url.isFileURL, root.isFileURL,
              url.path.hasPrefix("/"), root.path.hasPrefix("/") else { return false }
        guard let candidate = physicalCanonicalURL(url),
              let canonicalRoot = physicalCanonicalURL(root) else { return false }
        return path(candidate.path, isBelow: canonicalRoot.path)
    }

    private static func path(_ candidate: String, isBelow root: String) -> Bool {
        candidate != root && candidate.hasPrefix(root + "/")
    }

    private static func physicalCanonicalURL(_ suppliedURL: URL) -> URL? {
        var existingAncestor = suppliedURL.standardizedFileURL
        var missingComponents: [String] = []
        var metadata = stat()
        while lstat(existingAncestor.path, &metadata) != 0 {
            guard errno == ENOENT,
                  existingAncestor.path != "/",
                  missingComponents.count < 32 else { return nil }
            let leaf = existingAncestor.lastPathComponent
            guard !leaf.isEmpty, leaf != ".", leaf != "..",
                  !leaf.contains("/") else { return nil }
            missingComponents.insert(leaf, at: 0)
            existingAncestor.deleteLastPathComponent()
        }
        var canonical = existingAncestor.resolvingSymlinksInPath().standardizedFileURL
        for component in missingComponents {
            canonical.appendPathComponent(component)
        }
        return canonical.standardizedFileURL
    }

    private static func isOwnedDirectory(_ url: URL) throws -> Bool {
        var metadata = stat()
        return lstat(url.path, &metadata) == 0
            && (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
            && metadata.st_uid == getuid()
    }

    private static func isOwnedRegularFile(_ url: URL) throws -> Bool {
        var metadata = stat()
        return lstat(url.path, &metadata) == 0
            && (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
            && metadata.st_uid == getuid()
    }

    static func recoverInterruptedOwner(
        configuration: D5EvidenceConfiguration,
        app: D5EvidenceResult.AppIdentity? = nil
    ) async throws -> D5EvidenceResult {
        try configuration.requireCurrentAuthority()
        guard configuration.role == .recovery,
              configuration.scenario == .interruptedDownload
                || configuration.scenario == .interruptedStaging else {
            throw D5EvidenceHarnessError.invalidConfiguration
        }
        let owner = try D5EvidenceResultStore.loadOwnerSibling(configuration: configuration)
        let expectedPhase: UpdateTransactionPhase = configuration.scenario == .interruptedDownload
            ? .downloading
            : .staging
        guard owner.status == .success,
              owner.disposition == .transactionOwner,
              let transactionID = owner.transactionID,
              owner.observedPhase == expectedPhase,
              owner.transactionCount == 1,
              Set(owner.sentinelSHA256.keys) == Set(D5EvidenceDescriptorDirectory.sentinelKeys),
              case .absent = LiveUpdateProcessIdentityChecker().status(for: owner.app.processIdentity.pid),
              let current = UpdateProcessIdentity.current(),
              UpdateProcessIdentity.lookup(pid: current.pid) == current else {
            throw D5EvidenceHarnessError.invalidOwnerResult
        }
        let store = try UpdateArtifactStore(root: configuration.updatesRoot)
        let coordinator = try UpdateTransactionCoordinator(
            root: configuration.updatesRoot,
            ownerIdentity: current,
            identityChecker: LiveUpdateProcessIdentityChecker()
        )
        let report = try await coordinator.recoverAtStartup(
            currentVersion: "0.1.0",
            artifactStore: store,
            instanceChecker: D5ExactCurrentInstanceChecker()
        )
        guard report.disposition == .recovered else {
            throw D5EvidenceHarnessError.recoveryDidNotComplete
        }
        let hashes = try hashInterruptedSentinels(configuration: configuration)
        guard hashes == owner.sentinelSHA256 else {
            throw D5EvidenceHarnessError.sentinelDrift
        }
        try configuration.requireCurrentAuthority()
        guard !FileManager.default.fileExists(
            atPath: configuration.updatesRoot.appendingPathComponent(transactionID.uuidString).path
        ), !FileManager.default.fileExists(
            atPath: configuration.updatesRoot.appendingPathComponent(".transaction-lock").path
        ) else {
            throw D5EvidenceHarnessError.recoveryDidNotComplete
        }
        return makeResult(
            configuration: configuration,
            processIdentity: current,
            app: app,
            status: .success,
            transactionID: transactionID,
            targetProcessIdentity: owner.app.processIdentity,
            observedPhase: expectedPhase,
            transactionCount: owner.transactionCount,
            finalizedObjects: report.finalizedObjects,
            disposition: .recovered,
            sentinelSHA256: hashes
        )
    }

    private static func hashInterruptedSentinels(
        configuration: D5EvidenceConfiguration
    ) throws -> [String: String] {
        try configuration.requireCurrentAuthority()
        let hashes = try configuration.withRunRootFileDescriptor { runRoot in
            let workspace = try D5EvidenceDescriptorDirectory.open(parent: runRoot, name: "Workspace")
            let settings = try D5EvidenceDescriptorDirectory.open(parent: runRoot, name: "Settings")
            let updates = try D5EvidenceDescriptorDirectory.open(parent: runRoot, name: "Updates")
            let unowned = try D5EvidenceDescriptorDirectory.open(
                parent: updates.rawValue,
                name: d5UnownedSentinelUUID.uuidString
            )
            return try [
                "workspace/sentinel.bin": workspace.hash(name: "sentinel.bin"),
                "settings/sentinel.bin": settings.hash(name: "sentinel.bin"),
                "updates/unowned/sentinel.bin": unowned.hash(name: "sentinel.bin"),
            ]
        }
        try configuration.requireCurrentAuthority()
        return hashes
    }

    static func terminateRecordedOwner(
        configuration: D5EvidenceConfiguration,
        signal: (Int32, Int32) -> Int32 = { Darwin.kill($0, $1) },
        identityLookup: (Int32) -> UpdateProcessIdentity? = {
            UpdateProcessIdentity.lookup(pid: $0)
        },
        beforeFinalIdentityCheck: () throws -> Void = {},
        processStatus: (Int32) -> UpdateProcessStatus = {
            LiveUpdateProcessIdentityChecker().status(for: $0)
        },
        timeout: Duration = .seconds(10),
        app: D5EvidenceResult.AppIdentity? = nil
    ) async throws -> D5EvidenceResult {
        try configuration.requireCurrentAuthority()
        guard configuration.role == .terminator,
              configuration.scenario == .interruptedDownload
                || configuration.scenario == .interruptedStaging else {
            throw D5EvidenceHarnessError.invalidConfiguration
        }
        let owner = try D5EvidenceResultStore.loadOwnerSibling(configuration: configuration)
        let expectedPhase: UpdateTransactionPhase = configuration.scenario == .interruptedDownload
            ? .downloading
            : .staging
        guard owner.status == .success,
              owner.disposition == .transactionOwner,
              let transactionID = owner.transactionID,
              owner.observedPhase == expectedPhase,
              owner.transactionCount == 1,
              owner.app.bundleIdentifier == D5EvidenceConfiguration.requiredBundleIdentifier else {
            throw D5EvidenceHarnessError.invalidOwnerResult
        }
        let target = owner.app.processIdentity
        try configuration.requireCurrentAuthority()
        guard identityLookup(target.pid) == target else {
            throw D5EvidenceHarnessError.processIdentityMismatch
        }
        try beforeFinalIdentityCheck()
        guard identityLookup(target.pid) == target else {
            throw D5EvidenceHarnessError.processIdentityMismatch
        }
        guard signal(target.pid, SIGKILL) == 0 else {
            throw D5EvidenceHarnessError.filesystem(errno)
        }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        // SIGKILL may leave a zombie until its parent reaps it. The Task 7 runner must
        // therefore wait for the owner concurrently while the terminator polls absence.
        while clock.now < deadline {
            try Task.checkCancellation()
            try configuration.requireCurrentAuthority()
            if case .absent = processStatus(target.pid) {
                return makeResult(
                    configuration: configuration,
                    app: app,
                    status: .success,
                    transactionID: transactionID,
                    targetProcessIdentity: target,
                    observedPhase: expectedPhase,
                    transactionCount: owner.transactionCount,
                    disposition: .terminated
                )
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw D5EvidenceHarnessError.processDidNotTerminate
    }

    static func exerciseDualInstance(
        ownerConfiguration: D5EvidenceConfiguration,
        contenderConfiguration: D5EvidenceConfiguration,
        ownerIdentity: UpdateProcessIdentity,
        contenderIdentity: UpdateProcessIdentity
    ) async throws -> (owner: D5EvidenceResult, contender: D5EvidenceResult) {
        try ownerConfiguration.requireCurrentAuthority()
        try contenderConfiguration.requireCurrentAuthority()
        guard ownerConfiguration.runID == contenderConfiguration.runID,
              ownerConfiguration.scenario == .dualInstance,
              contenderConfiguration.scenario == .dualInstance,
              ownerConfiguration.role == .owner,
              contenderConfiguration.role == .contender,
              ownerConfiguration.updatesRoot == contenderConfiguration.updatesRoot,
              ownerIdentity != contenderIdentity else {
            throw D5EvidenceHarnessError.invalidConfiguration
        }

        let store = try UpdateArtifactStore(root: ownerConfiguration.updatesRoot)
        let ownerCoordinator = try UpdateTransactionCoordinator(
            root: ownerConfiguration.updatesRoot,
            ownerIdentity: ownerIdentity,
            identityChecker: LiveUpdateProcessIdentityChecker()
        )
        let ownerLease: UpdateTransactionLease
        switch try await ownerCoordinator.acquire(version: evidenceVersion, sha: evidenceSHA256) {
        case .new(let lease): ownerLease = lease
        default: throw D5EvidenceHarnessError.unexpectedAcquisition
        }
        let transactionID = await ownerLease.transactionID
        let transactionRoot = try store.allocate(transactionID: transactionID)
        _ = try await ownerLease.registerOwnedArtifacts([transactionRoot], using: store)

        let contenderCoordinator = try UpdateTransactionCoordinator(
            root: contenderConfiguration.updatesRoot,
            ownerIdentity: contenderIdentity,
            identityChecker: LiveUpdateProcessIdentityChecker()
        )
        let contenderDisposition: D5EvidenceResult.Disposition
        switch try await contenderCoordinator.acquire(version: evidenceVersion, sha: evidenceSHA256) {
        case .busy: contenderDisposition = .busy
        case .ambiguous: contenderDisposition = .ambiguous
        default: throw D5EvidenceHarnessError.contenderAcquiredOwnership
        }
        let count = try canonicalTransactionCount(configuration: ownerConfiguration)
        guard count == 1 else { throw D5EvidenceHarnessError.invalidTransactionCount }
        try ownerConfiguration.requireCurrentAuthority()
        try contenderConfiguration.requireCurrentAuthority()

        return (
            makeResult(
                configuration: ownerConfiguration,
                processIdentity: ownerIdentity,
                status: .success,
                transactionID: transactionID,
                observedPhase: .downloading,
                transactionCount: count,
                disposition: .transactionOwner
            ),
            makeResult(
                configuration: contenderConfiguration,
                processIdentity: contenderIdentity,
                status: .success,
                transactionID: transactionID,
                observedPhase: .downloading,
                transactionCount: count,
                disposition: contenderDisposition
            )
        )
    }

    struct Outcome {
        enum Publication: Equatable { case callerPublishes, alreadyPublished, suppressed }
        let result: D5EvidenceResult
        let publication: Publication
        let forcedExitStatus: Int32?

        init(
            result: D5EvidenceResult,
            publication: Publication,
            forcedExitStatus: Int32? = nil
        ) {
            self.result = result
            self.publication = publication
            self.forcedExitStatus = forcedExitStatus
        }
    }

    static func execute(configuration: D5EvidenceConfiguration) async -> Int32 {
        await execute(
            configuration: configuration,
            runOutcome: { await runOutcome(configuration: $0) },
            publish: { try D5EvidenceResultStore.publish($0, configuration: $1) }
        )
    }

    static func execute(
        configuration: D5EvidenceConfiguration,
        run: (D5EvidenceConfiguration) async -> D5EvidenceResult,
        publish: (D5EvidenceResult, D5EvidenceConfiguration) throws -> Void
    ) async -> Int32 {
        await execute(
            configuration: configuration,
            runOutcome: { .init(result: await run($0), publication: .callerPublishes) },
            publish: publish
        )
    }

    static func execute(
        configuration: D5EvidenceConfiguration,
        runOutcome: (D5EvidenceConfiguration) async -> Outcome,
        publish: (D5EvidenceResult, D5EvidenceConfiguration) throws -> Void
    ) async -> Int32 {
        let outcome = await runOutcome(configuration)
        do {
            switch outcome.publication {
            case .callerPublishes:
                try publish(outcome.result, configuration)
            case .alreadyPublished:
                guard try D5EvidenceResultStore.load(configuration: configuration) == outcome.result else {
                    return publicationFailureExitStatus
                }
            case .suppressed:
                return outcome.forcedExitStatus ?? scenarioFailureExitStatus
            }
        } catch {
            return publicationFailureExitStatus
        }
        if let forcedExitStatus = outcome.forcedExitStatus { return forcedExitStatus }
        switch outcome.result.status {
        case .success:
            return successExitStatus
        case .stagedFailure, .failure:
            return scenarioFailureExitStatus
        }
    }

    static func run(configuration: D5EvidenceConfiguration) async -> D5EvidenceResult {
        await runOutcome(configuration: configuration).result
    }

    static func runOutcome(
        configuration: D5EvidenceConfiguration,
        appOverride: D5EvidenceResult.AppIdentity? = nil,
        now: Date = Date(),
        launcherOverride: D5RecordingZshInstallLauncher? = nil
    ) async -> Outcome {
        let processIdentity = UpdateProcessIdentity.current()
            ?? UpdateProcessIdentity(pid: -1, startSeconds: 0, startMicroseconds: 0)
        let defaultApp = D5EvidenceResult.AppIdentity(
            bundleIdentifier: Bundle.main.bundleIdentifier ?? "",
            executablePath: Bundle.main.executableURL?.path ?? "",
            processIdentity: processIdentity
        )
        let resolvedApp = appOverride ?? defaultApp
        let bundleIdentifier = resolvedApp.bundleIdentifier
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

        do {
            switch (configuration.scenario, configuration.role) {
            case (.dualInstance, .owner):
                try requireActualApp(configuration: configuration, app: resolvedApp)
                return try await runDualOwner(configuration: configuration, app: resolvedApp, isolation: isolation)
            case (.dualInstance, .contender):
                try requireActualApp(configuration: configuration, app: resolvedApp)
                return .init(
                    result: try await runDualContender(configuration: configuration, app: resolvedApp, isolation: isolation),
                    publication: .callerPublishes
                )
            case (.interruptedDownload, .owner), (.interruptedStaging, .owner):
                try requireActualApp(configuration: configuration, app: resolvedApp)
                return try await runInterruptedOwner(configuration: configuration, app: resolvedApp, isolation: isolation)
            case (.interruptedDownload, .terminator), (.interruptedStaging, .terminator):
                try requireActualApp(configuration: configuration, app: resolvedApp)
                return .init(
                    result: try await terminateRecordedOwner(configuration: configuration, app: resolvedApp),
                    publication: .callerPublishes
                )
            case (.interruptedDownload, .recovery), (.interruptedStaging, .recovery):
                try requireActualApp(configuration: configuration, app: resolvedApp)
                return .init(
                    result: try await recoverInterruptedOwner(configuration: configuration, app: resolvedApp),
                    publication: .callerPublishes
                )
            case (.legacySweep, .sweep):
                try requireActualApp(configuration: configuration, app: resolvedApp)
                return .init(
                    result: try await runLegacySweep(
                        configuration: configuration,
                        app: resolvedApp,
                        isolation: isolation,
                        now: now
                    ),
                    publication: .callerPublishes
                )
            case (.successfulInstall, .install):
                try requireActualApp(configuration: configuration, app: resolvedApp)
                let executableURL = URL(fileURLWithPath: resolvedApp.executablePath)
                let sourceAppURL = executableURL
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                let launcher = launcherOverride ?? D5RecordingZshInstallLauncher()
                do {
                    return .init(
                        result: try await runSuccessfulInstall(
                            configuration: configuration,
                            app: resolvedApp,
                            sourceAppURL: sourceAppURL,
                            launcher: launcher
                        ),
                        publication: .callerPublishes
                    )
                } catch {
                    let primaryError = error
                    var cleanupError: Error?
                    do {
                        try launcher.terminateAndReapIfNeeded()
                    } catch {
                        cleanupError = error
                    }
                    let helperTerminated = launcher.helperIdentity.map {
                        UpdateProcessIdentity.lookup(pid: $0.pid) == nil
                    } ?? true
                    let brokerTerminated = launcher.brokerIdentity.map {
                        UpdateProcessIdentity.lookup(pid: $0.pid) == nil
                    } ?? true
                    let helperPairComplete = (launcher.helperIdentity == nil)
                        == (launcher.helperExitStatus == nil)
                    let brokerPairComplete = (launcher.brokerIdentity == nil)
                        == (launcher.brokerExitStatus == nil)
                    let preIdentityCleanupFailure: Bool
                    if let harnessError = primaryError as? D5EvidenceHarnessError,
                       case .helperCleanupFailed = harnessError {
                        preIdentityCleanupFailure = launcher.helperIdentity == nil
                            && launcher.brokerIdentity == nil
                    } else {
                        preIdentityCleanupFailure = false
                    }
                    let publishable = helperTerminated
                        && brokerTerminated
                        && helperPairComplete
                        && brokerPairComplete
                        && (launcher.helperIdentity == nil || launcher.brokerIdentity != nil)
                        && !preIdentityCleanupFailure
                    let cleanupDescription = cleanupError.map {
                        "; cleanup failed: \(String(describing: $0))"
                    } ?? ""
                    let failure = makeResult(
                        configuration: configuration,
                        app: resolvedApp,
                        status: .failure,
                        helperProcessIdentity: launcher.helperIdentity,
                        helperExitStatus: launcher.helperExitStatus,
                        brokerProcessIdentity: launcher.brokerIdentity,
                        brokerExitStatus: launcher.brokerExitStatus,
                        disposition: .ambiguous,
                        isolation: isolation,
                        error: "scenario failed: \(pair): \(String(describing: primaryError))\(cleanupDescription)"
                    )
                    guard publishable else {
                        return .init(
                            result: failure,
                            publication: .suppressed,
                            forcedExitStatus: scenarioFailureExitStatus
                        )
                    }
                    return .init(
                        result: failure,
                        publication: .callerPublishes
                    )
                }
            default:
                return .init(result: result(
                    configuration: configuration,
                    app: resolvedApp,
                    isolation: isolation,
                    status: .failure,
                    disposition: .invalidScenarioRole,
                    error: "invalid scenario role: \(pair)"
                ), publication: .callerPublishes)
            }
        } catch {
            if let published = try? D5EvidenceResultStore.load(configuration: configuration) {
                return .init(
                    result: published,
                    publication: .alreadyPublished,
                    forcedExitStatus: scenarioFailureExitStatus
                )
            }
            return .init(result: result(
                configuration: configuration,
                app: resolvedApp,
                isolation: isolation,
                status: .failure,
                disposition: .ambiguous,
                error: "scenario failed: \(pair): \(String(describing: error))"
            ), publication: .callerPublishes)
        }
    }

    private static func runLegacySweep(
        configuration: D5EvidenceConfiguration,
        app: D5EvidenceResult.AppIdentity,
        isolation: D5EvidenceResult.IsolationAssertions,
        now: Date
    ) async throws -> D5EvidenceResult {
        try configuration.requireCurrentAuthority()
        guard configuration.scenario == .legacySweep,
              configuration.role == .sweep else {
            throw D5EvidenceHarnessError.invalidConfiguration
        }
        let store = try UpdateArtifactStore(root: configuration.updatesRoot)
        let coordinator = try UpdateTransactionCoordinator(
            root: configuration.updatesRoot,
            ownerIdentity: app.processIdentity,
            identityChecker: LiveUpdateProcessIdentityChecker()
        )
        guard store.rootIdentity == coordinator.rootIdentity else {
            throw D5EvidenceHarnessError.invalidConfiguration
        }

        let before = try D5LegacyEvidenceSnapshot.captureDirectChildren(
            configuration: configuration,
            expectedRootIdentity: store.rootIdentity,
            limits: .evidence
        )
        let accepted = before.filter { relativeName, entry in
            D5LegacyEvidenceSnapshot.isStrictOldLegacyEntry(
                relativeName: relativeName,
                entry: entry,
                now: now
            )
        }
        let preserved = before.filter { accepted[$0.key] == nil }
        let acceptedNames = accepted.keys.sorted()
        let preservedNames = preserved.keys.sorted()
        guard D5LegacyEvidenceSnapshot.hasRequiredAcceptedKinds(
            acceptedNames,
            entries: accepted
        ), !preservedNames.isEmpty else {
            throw D5EvidenceHarnessError.invalidLegacyMatrix
        }

        let first = try await coordinator.sweepLegacyArtifactsAtStartup(
            instanceChecker: D5ExactCurrentInstanceChecker(),
            now: now
        )
        guard first.disposition == .completed,
              first.finalizedObjects == acceptedNames.count,
              first.permanentlyRetainedAmbiguousEntries == preservedNames.count else {
            throw D5EvidenceHarnessError.legacySweepDidNotComplete
        }
        try configuration.requireCurrentAuthority()
        let after = try D5LegacyEvidenceSnapshot.captureDirectChildren(
            configuration: configuration,
            expectedRootIdentity: store.rootIdentity,
            limits: .evidence
        )
        guard Set(after.keys) == Set(preservedNames),
              preserved.allSatisfy({ after[$0.key] == $0.value }) else {
            throw D5EvidenceHarnessError.ambiguousLegacyDeletion
        }

        let firstTree = try D5LegacyEvidenceSnapshot.captureWholeTree(
            configuration: configuration,
            expectedRootIdentity: store.rootIdentity,
            limits: .evidence
        )
        guard let marker = firstTree[".legacy-update-sweep.json"],
              marker.kind == .regular,
              marker.identity.device > 0,
              marker.identity.inode > 0 else {
            throw D5EvidenceHarnessError.invalidLegacyMarker
        }
        let second = try await coordinator.sweepLegacyArtifactsAtStartup(
            instanceChecker: D5ExactCurrentInstanceChecker(),
            now: now.addingTimeInterval(200_000)
        )
        guard second.disposition == .alreadyCompleted,
              second.finalizedObjects == 0,
              second.permanentlyRetainedAmbiguousEntries == 0,
              try D5LegacyEvidenceSnapshot.captureWholeTree(
                configuration: configuration,
                expectedRootIdentity: store.rootIdentity,
                limits: .evidence
              ) == firstTree else {
            throw D5EvidenceHarnessError.legacySweepRepeatedWork
        }
        try configuration.requireCurrentAuthority()
        let preservedHashes = Dictionary(
            uniqueKeysWithValues: preserved.map { ($0.key, $0.value.contentDigest) }
        )

        return makeResult(
            configuration: configuration,
            app: app,
            status: .success,
            finalizedObjects: first.finalizedObjects,
            disposition: .swept,
            acceptedNames: acceptedNames,
            preservedNames: preservedNames,
            legacyMarkerIdentity: marker.identity,
            ambiguousDeletionCount: 0,
            sentinelSHA256: preservedHashes,
            isolation: isolation
        )
    }

    private static func requireActualApp(
        configuration: D5EvidenceConfiguration,
        app: D5EvidenceResult.AppIdentity
    ) throws {
        try configuration.requireCurrentAuthority()
        guard app.bundleIdentifier == D5EvidenceConfiguration.requiredBundleIdentifier,
              app.processIdentity == UpdateProcessIdentity.current(),
              UpdateProcessIdentity.lookup(pid: app.processIdentity.pid) == app.processIdentity else {
            throw D5EvidenceHarnessError.invalidConfiguration
        }
    }

    private static func runDualOwner(
        configuration: D5EvidenceConfiguration,
        app: D5EvidenceResult.AppIdentity,
        isolation: D5EvidenceResult.IsolationAssertions
    ) async throws -> Outcome {
        let store = try UpdateArtifactStore(root: configuration.updatesRoot)
        let coordinator = try UpdateTransactionCoordinator(
            root: configuration.updatesRoot,
            ownerIdentity: app.processIdentity,
            identityChecker: LiveUpdateProcessIdentityChecker()
        )
        guard case .new(let lease) = try await coordinator.acquire(
            version: evidenceVersion,
            sha: evidenceSHA256
        ) else { throw D5EvidenceHarnessError.unexpectedAcquisition }
        let transactionID = await lease.transactionID
        let transactionRoot = try store.allocate(transactionID: transactionID)
        _ = try await lease.registerOwnedArtifacts([transactionRoot], using: store)
        let count = try canonicalTransactionCount(configuration: configuration)
        guard count == 1 else { throw D5EvidenceHarnessError.invalidTransactionCount }
        let owner = makeResult(
            configuration: configuration,
            app: app,
            status: .success,
            transactionID: transactionID,
            observedPhase: .downloading,
            transactionCount: count,
            disposition: .transactionOwner,
            isolation: isolation
        )
        try configuration.requireCurrentAuthority()
        try D5EvidenceResultStore.publish(owner, configuration: configuration)
        try configuration.requireCurrentAuthority()
        try D5EvidenceGateStore.publishStart(configuration: configuration)
        try configuration.requireCurrentAuthority()
        try await D5EvidenceGateStore.waitForContinue(configuration: configuration)
        try configuration.requireCurrentAuthority()
        return .init(result: owner, publication: .alreadyPublished)
    }

    private static func runDualContender(
        configuration: D5EvidenceConfiguration,
        app: D5EvidenceResult.AppIdentity,
        isolation: D5EvidenceResult.IsolationAssertions
    ) async throws -> D5EvidenceResult {
        let owner = try D5EvidenceResultStore.loadOwnerSibling(configuration: configuration)
        guard owner.status == .success,
              owner.disposition == .transactionOwner,
              owner.observedPhase == .downloading,
              owner.transactionCount == 1,
              let transactionID = owner.transactionID,
              UpdateProcessIdentity.lookup(pid: owner.app.processIdentity.pid) == owner.app.processIdentity else {
            throw D5EvidenceHarnessError.invalidOwnerResult
        }
        let coordinator = try UpdateTransactionCoordinator(
            root: configuration.updatesRoot,
            ownerIdentity: app.processIdentity,
            identityChecker: LiveUpdateProcessIdentityChecker()
        )
        let disposition: D5EvidenceResult.Disposition
        switch try await coordinator.acquire(version: evidenceVersion, sha: evidenceSHA256) {
        case .busy: disposition = .busy
        case .ambiguous: disposition = .ambiguous
        default: throw D5EvidenceHarnessError.contenderAcquiredOwnership
        }
        try configuration.requireCurrentAuthority()
        let manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: configuration.updatesRoot.appendingPathComponent(".transaction-lock/manifest.json"))
        )
        guard manifest.transactionID == transactionID,
              manifest.owner == owner.app.processIdentity,
              try canonicalTransactionCount(configuration: configuration) == 1 else {
            throw D5EvidenceHarnessError.invalidManifest
        }
        return makeResult(
            configuration: configuration,
            app: app,
            status: .success,
            transactionID: transactionID,
            observedPhase: manifest.phase,
            transactionCount: 1,
            disposition: disposition,
            isolation: isolation
        )
    }

    @MainActor
    private static func runInterruptedOwner(
        configuration: D5EvidenceConfiguration,
        app: D5EvidenceResult.AppIdentity,
        isolation: D5EvidenceResult.IsolationAssertions
    ) async throws -> Outcome {
        let sentinels = try seedInterruptedSentinels(configuration: configuration)
        func publishBlocked(_ observation: D5InterruptedObservation) throws {
            let expectedPhase: UpdateTransactionPhase = configuration.scenario == .interruptedDownload
                ? .downloading
                : .staging
            guard observation.phase == expectedPhase,
                  (expectedPhase == .downloading
                    ? observation.partialBytes == D5BlockingDownloader.partialBytes
                    : observation.partialBytes == D5BlockingExtractor.partialBytes) else {
                throw D5EvidenceHarnessError.invalidManifest
            }
            let owner = makeResult(
                configuration: configuration,
                app: app,
                status: .success,
                transactionID: observation.transactionID,
                observedPhase: observation.phase,
                transactionCount: observation.transactionCount,
                disposition: .transactionOwner,
                sentinelSHA256: sentinels,
                isolation: isolation
            )
            try configuration.requireCurrentAuthority()
            try D5EvidenceResultStore.publish(owner, configuration: configuration)
            try configuration.requireCurrentAuthority()
            try D5EvidenceGateStore.publishStart(configuration: configuration)
            try configuration.requireCurrentAuthority()
        }

        let downloader: UpdateDownloading
        let extractor: UpdateArchiveExtracting
        if configuration.scenario == .interruptedDownload {
            downloader = D5BlockingDownloader(onBlocked: publishBlocked)
            extractor = D5DeterministicExtractor()
        } else {
            downloader = D5DeterministicDownloader()
            extractor = D5BlockingExtractor(
                onBlocked: publishBlocked,
                pause: { while true { _ = Darwin.pause() } }
            )
        }
        let environment = try D5EvidenceControllerEnvironment(
            configuration: configuration,
            ownerIdentity: app.processIdentity,
            downloader: downloader,
            extractor: extractor
        )
        let controller = UpdateController(environment: environment)
        await controller.processHeartbeatUpdate(D5EvidenceControllerEnvironment.updateFixture)
        throw D5EvidenceHarnessError.interruptedOwnerReturned
    }

    private static func result(
        configuration: D5EvidenceConfiguration,
        app: D5EvidenceResult.AppIdentity,
        isolation: D5EvidenceResult.IsolationAssertions,
        status: D5EvidenceResult.Status,
        disposition: D5EvidenceResult.Disposition?,
        error: String
    ) -> D5EvidenceResult {
        makeResult(
            configuration: configuration,
            app: app,
            status: status,
            disposition: disposition,
            isolation: isolation,
            error: error
        )
    }

    private static let evidenceVersion = "9999.0.0"
    private static let evidenceSHA256 = String(repeating: "a", count: 64)

    private static func makeResult(
        configuration: D5EvidenceConfiguration,
        processIdentity: UpdateProcessIdentity? = nil,
        app: D5EvidenceResult.AppIdentity? = nil,
        status: D5EvidenceResult.Status,
        transactionID: UUID? = nil,
        targetProcessIdentity: UpdateProcessIdentity? = nil,
        helperProcessIdentity: UpdateProcessIdentity? = nil,
        helperExitStatus: Int32? = nil,
        brokerProcessIdentity: UpdateProcessIdentity? = nil,
        brokerExitStatus: Int32? = nil,
        observedPhase: UpdateTransactionPhase? = nil,
        transactionCount: Int? = nil,
        finalizedObjects: Int? = nil,
        disposition: D5EvidenceResult.Disposition? = nil,
        acceptedNames: [String]? = nil,
        preservedNames: [String]? = nil,
        legacyMarkerIdentity: UpdateFilesystemIdentity? = nil,
        ambiguousDeletionCount: Int? = nil,
        sentinelSHA256: [String: String] = [:],
        residuals: D5EvidenceResult.ResidualInventory = .init([:]),
        isolation: D5EvidenceResult.IsolationAssertions = .isolatedDefaults,
        error: String? = nil
    ) -> D5EvidenceResult {
        let identity = processIdentity
            ?? UpdateProcessIdentity.current()
            ?? UpdateProcessIdentity(pid: -1, startSeconds: 0, startMicroseconds: 0)
        return D5EvidenceResult(
            configuration: configuration,
            app: app ?? .init(
                bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
                executablePath: configuration.runRoot.appendingPathComponent("Nusto.app/Contents/MacOS/Nusto").path,
                processIdentity: identity
            ),
            status: status,
            transactionID: transactionID,
            targetProcessIdentity: targetProcessIdentity,
            helperProcessIdentity: helperProcessIdentity,
            helperExitStatus: helperExitStatus,
            brokerProcessIdentity: brokerProcessIdentity,
            brokerExitStatus: brokerExitStatus,
            observedPhase: observedPhase,
            transactionCount: transactionCount,
            finalizedObjects: finalizedObjects,
            disposition: disposition,
            acceptedNames: acceptedNames,
            preservedNames: preservedNames,
            legacyMarkerIdentity: legacyMarkerIdentity,
            ambiguousDeletionCount: ambiguousDeletionCount,
            sentinelSHA256: sentinelSHA256,
            residuals: residuals,
            isolation: isolation,
            error: error
        )
    }

    private static func canonicalTransactionCount(
        configuration: D5EvidenceConfiguration
    ) throws -> Int {
        try configuration.requireCurrentAuthority()
        let entries = try FileManager.default.contentsOfDirectory(
            at: configuration.updatesRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        )
        let count = entries.filter { url in
            guard UUID(uuidString: url.lastPathComponent)?.uuidString == url.lastPathComponent else {
                return false
            }
            return (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }.count
        try configuration.requireCurrentAuthority()
        return count
    }
}

enum D5EvidenceHarnessError: Error {
    case invalidConfiguration
    case unexpectedAcquisition
    case contenderAcquiredOwnership
    case invalidTransactionCount
    case invalidTransactionRoot
    case invalidManifest
    case filesystem(Int32)
    case invalidOwnerResult
    case processIdentityMismatch
    case processDidNotTerminate
    case recoveryDidNotComplete
    case sentinelDrift
    case interruptedOwnerReturned
    case invalidLegacyMatrix
    case legacySweepDidNotComplete
    case ambiguousLegacyDeletion
    case invalidLegacyMarker
    case legacySweepRepeatedWork
    case invalidResidualTree
    case invalidSuccessfulInstallSourcePath
    case invalidSuccessfulInstallSourceDirectory
    case invalidSuccessfulInstallSourceExecutable
    case invalidSuccessfulInstallManifest
    case invalidSuccessfulInstallHandoff
    case invalidSuccessfulInstallPath(String)
    case installDidNotBecomeReady
    case helperDidNotExit
    case helperFailed
    case helperCleanupFailed
    case invalidDescriptorOperation
    case successfulInstallResidual(String)
}

private struct D5ExactCurrentInstanceChecker: UpdateInstanceChecking {
    func status(current: UpdateProcessIdentity) -> UpdateInstanceStatus {
        guard UpdateProcessIdentity.lookup(pid: current.pid) == current else { return .unknown }
        return .exactlyCurrent(current)
    }
}

extension UpdateFilesystemIdentity: Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(device)
        hasher.combine(inode)
    }
}

struct D5LegacySnapshotLimits: Equatable {
    static let evidence = Self(
        maxDepth: 32,
        maxEntries: 4_096,
        maxTotalRegularBytes: 16 * 1_048_576
    )

    let maxDepth: Int
    let maxEntries: Int
    let maxTotalRegularBytes: Int64
}

struct D5LegacySnapshotTraversalBudget {
    private let limits: D5LegacySnapshotLimits
    private var visitedDirectories: Set<UpdateFilesystemIdentity> = []
    private var entryCount = 0
    private var totalRegularBytes: Int64 = 0

    init(limits: D5LegacySnapshotLimits) {
        self.limits = limits
    }

    var remainingEntries: Int { max(0, limits.maxEntries - entryCount) }

    mutating func registerRoot(_ identity: UpdateFilesystemIdentity) throws {
        guard limits.maxDepth >= 0,
              limits.maxEntries > 0,
              limits.maxTotalRegularBytes >= 0,
              identity.device > 0,
              identity.inode > 0,
              visitedDirectories.insert(identity).inserted else {
            throw D5EvidenceHarnessError.invalidLegacyMatrix
        }
    }

    mutating func registerDirectory(
        _ identity: UpdateFilesystemIdentity,
        depth: Int
    ) throws {
        try registerEntry(depth: depth)
        guard identity.device > 0,
              identity.inode > 0,
              visitedDirectories.insert(identity).inserted else {
            throw D5EvidenceHarnessError.invalidLegacyMatrix
        }
    }

    mutating func registerLeaf(depth: Int) throws {
        try registerEntry(depth: depth)
    }

    mutating func registerRegularFile(byteCount: Int64, depth: Int) throws {
        try registerEntry(depth: depth)
        guard byteCount >= 0,
              byteCount <= limits.maxTotalRegularBytes - totalRegularBytes else {
            throw D5EvidenceHarnessError.invalidLegacyMatrix
        }
        totalRegularBytes += byteCount
    }

    private mutating func registerEntry(depth: Int) throws {
        guard depth >= 0,
              depth <= limits.maxDepth,
              entryCount < limits.maxEntries else {
            throw D5EvidenceHarnessError.invalidLegacyMatrix
        }
        entryCount += 1
    }
}

enum D5LegacyEvidenceSnapshot {
    enum Kind: String, Codable, Equatable {
        case directory
        case regular
        case symbolicLink
    }

    struct Entry: Codable, Equatable {
        let identity: UpdateFilesystemIdentity
        let kind: Kind
        let size: Int64
        let modificationSeconds: Int64
        let modificationNanoseconds: Int64
        let changeSeconds: Int64
        let changeNanoseconds: Int64
        let contentDigest: String
        let structuralDigest: String

        var modificationDate: Date {
            Date(timeIntervalSince1970: TimeInterval(modificationSeconds)
                + TimeInterval(modificationNanoseconds) / 1_000_000_000)
        }
    }

    private struct DigestChild: Codable {
        let name: String
        let kind: Kind
        let digest: String
    }

    private struct StructuralChild: Codable {
        let name: String
        let entry: Entry
    }

    private struct StructuralNode: Codable {
        let identity: UpdateFilesystemIdentity
        let kind: Kind
        let size: Int64
        let modificationSeconds: Int64
        let modificationNanoseconds: Int64
        let changeSeconds: Int64
        let changeNanoseconds: Int64
        let contentDigest: String
        let children: [StructuralChild]
    }

    private struct DirectorySnapshot {
        let contentDigest: String
        let structuralChildren: [StructuralChild]
    }

    static func captureDirectChildren(
        configuration: D5EvidenceConfiguration,
        expectedRootIdentity: UpdateFilesystemIdentity,
        limits: D5LegacySnapshotLimits
    ) throws -> [String: Entry] {
        try withBoundUpdatesRoot(
            configuration: configuration,
            expectedIdentity: expectedRootIdentity
        ) { root in
            var budget = D5LegacySnapshotTraversalBudget(limits: limits)
            try budget.registerRoot(expectedRootIdentity)
            var result: [String: Entry] = [:]
            for parentName in ["Downloads", "Staging"] {
                let parent = try openOwnedDirectory(parent: root, name: parentName)
                defer { close(parent) }
                let parentIdentity = try directoryIdentity(parent)
                try budget.registerDirectory(parentIdentity, depth: 1)
                for name in try directChildren(
                    parent,
                    maximumNames: budget.remainingEntries
                ) {
                    result["\(parentName)/\(name)"] = try snapshot(
                        parent: parent,
                        name: name,
                        depth: 2,
                        budget: &budget
                    )
                }
                try requireDirectoryIdentity(parent, expected: parentIdentity)
            }
            return result
        }
    }

    static func captureWholeTree(
        configuration: D5EvidenceConfiguration,
        expectedRootIdentity: UpdateFilesystemIdentity,
        limits: D5LegacySnapshotLimits
    ) throws -> [String: Entry] {
        try withBoundUpdatesRoot(
            configuration: configuration,
            expectedIdentity: expectedRootIdentity
        ) { root in
            var budget = D5LegacySnapshotTraversalBudget(limits: limits)
            try budget.registerRoot(expectedRootIdentity)
            var result: [String: Entry] = [:]
            for name in try directChildren(root, maximumNames: budget.remainingEntries) {
                result[name] = try snapshot(
                    parent: root,
                    name: name,
                    depth: 1,
                    budget: &budget
                )
            }
            return result
        }
    }

    static func isStrictOldLegacyEntry(
        relativeName: String,
        entry: Entry,
        now: Date
    ) -> Bool {
        let components = relativeName.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 2,
              entry.modificationDate < now.addingTimeInterval(-86_400) else {
            return false
        }
        let parent = String(components[0])
        let name = String(components[1])
        switch parent {
        case "Downloads":
            return entry.kind == .directory && UUID(uuidString: name)?.uuidString == name
        case "Staging":
            if safeVersion(name) { return entry.kind == .directory }
            let prefix = "install-"
            let suffix = ".zsh"
            guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return false }
            let version = String(name.dropFirst(prefix.count).dropLast(suffix.count))
            return entry.kind == .regular && safeVersion(version)
        default:
            return false
        }
    }

    static func hasRequiredAcceptedKinds(
        _ names: [String],
        entries: [String: Entry]
    ) -> Bool {
        var download = false
        var staging = false
        var script = false
        for name in names {
            guard let entry = entries[name] else { return false }
            if name.hasPrefix("Downloads/") && entry.kind == .directory {
                download = true
            } else if name.hasPrefix("Staging/install-") && entry.kind == .regular {
                script = true
            } else if name.hasPrefix("Staging/") && entry.kind == .directory {
                staging = true
            }
        }
        return download && staging && script
    }

    private static func safeVersion(_ value: String) -> Bool {
        value.contains(".")
            && value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && $0.unicodeScalars.allSatisfy { (48...57).contains($0.value) }
            }
    }

    private static func snapshot(
        parent: Int32,
        name: String,
        depth: Int,
        budget: inout D5LegacySnapshotTraversalBudget
    ) throws -> Entry {
        var metadata = stat()
        guard name.withCString({ fstatat(parent, $0, &metadata, AT_SYMLINK_NOFOLLOW) }) == 0,
              metadata.st_uid == getuid() else {
            throw D5EvidenceHarnessError.invalidLegacyMatrix
        }
        let identity = filesystemIdentity(metadata)
        let kind: Kind
        let contentDigest: String
        let structuralChildren: [StructuralChild]
        switch metadata.st_mode & mode_t(S_IFMT) {
        case mode_t(S_IFREG):
            kind = .regular
            contentDigest = try regularDigest(
                parent: parent,
                name: name,
                expectedIdentity: identity,
                depth: depth,
                budget: &budget
            )
            structuralChildren = []
        case mode_t(S_IFDIR):
            kind = .directory
            try budget.registerDirectory(identity, depth: depth)
            let directory = try directorySnapshot(
                parent: parent,
                name: name,
                expectedIdentity: identity,
                depth: depth,
                budget: &budget
            )
            contentDigest = directory.contentDigest
            structuralChildren = directory.structuralChildren
        case mode_t(S_IFLNK):
            kind = .symbolicLink
            try budget.registerLeaf(depth: depth)
            contentDigest = try symbolicLinkDigest(
                parent: parent,
                name: name,
                expectedIdentity: identity
            )
            structuralChildren = []
        default:
            throw D5EvidenceHarnessError.invalidLegacyMatrix
        }
        try requireStableMetadata(
            metadata,
            parent: parent,
            name: name
        )
        return Entry(
            identity: identity,
            kind: kind,
            size: Int64(metadata.st_size),
            modificationSeconds: Int64(metadata.st_mtimespec.tv_sec),
            modificationNanoseconds: Int64(metadata.st_mtimespec.tv_nsec),
            changeSeconds: Int64(metadata.st_ctimespec.tv_sec),
            changeNanoseconds: Int64(metadata.st_ctimespec.tv_nsec),
            contentDigest: contentDigest,
            structuralDigest: try structuralDigest(
                metadata: metadata,
                kind: kind,
                contentDigest: contentDigest,
                children: structuralChildren
            )
        )
    }

    private static func regularDigest(
        parent: Int32,
        name: String,
        expectedIdentity: UpdateFilesystemIdentity,
        depth: Int,
        budget: inout D5LegacySnapshotTraversalBudget
    ) throws -> String {
        let descriptor = name.withCString {
            openat(parent, $0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        defer { close(descriptor) }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              filesystemIdentity(metadata) == expectedIdentity,
              (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              metadata.st_uid == getuid(),
              metadata.st_size >= 0 else {
            throw D5EvidenceHarnessError.invalidLegacyMatrix
        }
        try budget.registerRegularFile(byteCount: metadata.st_size, depth: depth)
        var data = Data(count: Int(metadata.st_size))
        let dataCount = data.count
        var offset = 0
        while offset < dataCount {
            let count = data.withUnsafeMutableBytes { bytes in
                pread(
                    descriptor,
                    bytes.baseAddress!.advanced(by: offset),
                    dataCount - offset,
                    off_t(offset)
                )
            }
            if count > 0 { offset += count; continue }
            if count < 0, errno == EINTR { continue }
            throw D5EvidenceHarnessError.filesystem(errno == 0 ? EIO : errno)
        }
        return digest(data)
    }

    private static func directorySnapshot(
        parent: Int32,
        name: String,
        expectedIdentity: UpdateFilesystemIdentity,
        depth: Int,
        budget: inout D5LegacySnapshotTraversalBudget
    ) throws -> DirectorySnapshot {
        let descriptor = try openOwnedDirectory(parent: parent, name: name)
        defer { close(descriptor) }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              filesystemIdentity(metadata) == expectedIdentity else {
            throw D5EvidenceHarnessError.invalidLegacyMatrix
        }
        var children: [DigestChild] = []
        var structuralChildren: [StructuralChild] = []
        for childName in try directChildren(
            descriptor,
            maximumNames: budget.remainingEntries
        ) {
            let child = try snapshot(
                parent: descriptor,
                name: childName,
                depth: depth + 1,
                budget: &budget
            )
            children.append(DigestChild(
                name: childName,
                kind: child.kind,
                digest: child.contentDigest
            ))
            structuralChildren.append(StructuralChild(name: childName, entry: child))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return DirectorySnapshot(
            contentDigest: digest(try encoder.encode(children)),
            structuralChildren: structuralChildren
        )
    }

    private static func structuralDigest(
        metadata: stat,
        kind: Kind,
        contentDigest: String,
        children: [StructuralChild]
    ) throws -> String {
        let node = StructuralNode(
            identity: filesystemIdentity(metadata),
            kind: kind,
            size: Int64(metadata.st_size),
            modificationSeconds: Int64(metadata.st_mtimespec.tv_sec),
            modificationNanoseconds: Int64(metadata.st_mtimespec.tv_nsec),
            changeSeconds: Int64(metadata.st_ctimespec.tv_sec),
            changeNanoseconds: Int64(metadata.st_ctimespec.tv_nsec),
            contentDigest: contentDigest,
            children: children
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return digest(try encoder.encode(node))
    }

    private static func symbolicLinkDigest(
        parent: Int32,
        name: String,
        expectedIdentity: UpdateFilesystemIdentity
    ) throws -> String {
        var bytes = [UInt8](repeating: 0, count: Int(PATH_MAX) + 1)
        let count = name.withCString { readlinkat(parent, $0, &bytes, bytes.count) }
        guard count >= 0, count < bytes.count else {
            throw D5EvidenceHarnessError.invalidLegacyMatrix
        }
        try requireIdentity(expectedIdentity, parent: parent, name: name)
        return digest(Data(bytes.prefix(count)))
    }

    private static func directChildren(
        _ descriptor: Int32,
        maximumNames: Int
    ) throws -> [String] {
        let duplicate = fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
        guard duplicate >= 0, let directory = fdopendir(duplicate) else {
            if duplicate >= 0 { close(duplicate) }
            throw D5EvidenceHarnessError.filesystem(errno)
        }
        defer { closedir(directory) }
        var names: [String] = []
        errno = 0
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            guard name != ".", name != ".." else { continue }
            guard !name.isEmpty, !name.contains("/") else {
                throw D5EvidenceHarnessError.invalidLegacyMatrix
            }
            guard names.count < maximumNames else {
                throw D5EvidenceHarnessError.invalidLegacyMatrix
            }
            names.append(name)
            errno = 0
        }
        guard errno == 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        return names.sorted()
    }

    private static func openOwnedDirectory(parent: Int32, name: String) throws -> Int32 {
        let descriptor = name.withCString {
            openat(parent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        do {
            try requireOwnedDirectory(descriptor)
            return descriptor
        } catch {
            close(descriptor)
            throw error
        }
    }

    private static func requireOwnedDirectory(_ descriptor: Int32) throws {
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              metadata.st_uid == getuid() else {
            throw D5EvidenceHarnessError.invalidLegacyMatrix
        }
    }

    private static func withBoundUpdatesRoot<T>(
        configuration: D5EvidenceConfiguration,
        expectedIdentity: UpdateFilesystemIdentity,
        body: (Int32) throws -> T
    ) throws -> T {
        let value = try configuration.withRunRootFileDescriptor { runRoot in
            let descriptor = "Updates".withCString {
                openat(
                    runRoot,
                    $0,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
                )
            }
            guard descriptor >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
            defer { close(descriptor) }
            try requireDirectoryIdentity(descriptor, expected: expectedIdentity)
            let value = try body(descriptor)
            try requireDirectoryIdentity(descriptor, expected: expectedIdentity)
            return value
        }
        try configuration.requireCurrentAuthority()
        return value
    }

    private static func directoryIdentity(_ descriptor: Int32) throws -> UpdateFilesystemIdentity {
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              metadata.st_uid == getuid() else {
            throw D5EvidenceHarnessError.invalidLegacyMatrix
        }
        return filesystemIdentity(metadata)
    }

    private static func requireDirectoryIdentity(
        _ descriptor: Int32,
        expected: UpdateFilesystemIdentity
    ) throws {
        guard try directoryIdentity(descriptor) == expected else {
            throw D5EvidenceHarnessError.invalidLegacyMatrix
        }
    }

    private static func requireIdentity(
        _ identity: UpdateFilesystemIdentity,
        parent: Int32,
        name: String
    ) throws {
        var metadata = stat()
        guard name.withCString({ fstatat(parent, $0, &metadata, AT_SYMLINK_NOFOLLOW) }) == 0,
              filesystemIdentity(metadata) == identity,
              metadata.st_uid == getuid() else {
            throw D5EvidenceHarnessError.invalidLegacyMatrix
        }
    }

    private static func requireStableMetadata(
        _ expected: stat,
        parent: Int32,
        name: String
    ) throws {
        var current = stat()
        guard name.withCString({ fstatat(parent, $0, &current, AT_SYMLINK_NOFOLLOW) }) == 0,
              current.st_dev == expected.st_dev,
              current.st_ino == expected.st_ino,
              current.st_mode == expected.st_mode,
              current.st_uid == expected.st_uid,
              current.st_size == expected.st_size,
              current.st_mtimespec.tv_sec == expected.st_mtimespec.tv_sec,
              current.st_mtimespec.tv_nsec == expected.st_mtimespec.tv_nsec,
              current.st_ctimespec.tv_sec == expected.st_ctimespec.tv_sec,
              current.st_ctimespec.tv_nsec == expected.st_ctimespec.tv_nsec else {
            throw D5EvidenceHarnessError.invalidLegacyMatrix
        }
    }

    private static func filesystemIdentity(_ metadata: stat) -> UpdateFilesystemIdentity {
        UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(metadata.st_dev)),
            inode: UInt64(metadata.st_ino)
        )
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

final class D5EvidenceSourceAppBinding {
    private let appURL: URL
    private let appDescriptor: Int32
    private let appIdentity: UpdateFilesystemIdentity
    private let contents: D5EvidenceDescriptorDirectory
    private let macOS: D5EvidenceDescriptorDirectory
    private let executableDescriptor: Int32
    private let executableIdentity: UpdateFilesystemIdentity

    init(_ suppliedAppURL: URL) throws {
        guard suppliedAppURL.isFileURL,
              suppliedAppURL.path.hasPrefix("/"),
              !suppliedAppURL.pathComponents.contains("."),
              !suppliedAppURL.pathComponents.contains("..") else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourcePath
        }
        let appURL = suppliedAppURL
        var pathInfo = stat()
        guard appURL.path.withCString({ lstat($0, &pathInfo) }) == 0,
              (pathInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              pathInfo.st_uid == getuid() else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
        }
        let appDescriptor = appURL.path.withCString {
            open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard appDescriptor >= 0 else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
        }
        do {
            var appInfo = stat()
            guard fstat(appDescriptor, &appInfo) == 0,
                  D5EvidenceSourceAppBinding.sameEntry(pathInfo, appInfo) else {
                throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
            }
            let contents = try D5EvidenceDescriptorDirectory.open(
                parent: appDescriptor,
                name: "Contents"
            )
            let macOS = try D5EvidenceDescriptorDirectory.open(
                parent: contents.rawValue,
                name: "MacOS"
            )
            let executableDescriptor = "Nusto".withCString {
                openat(
                    macOS.rawValue,
                    $0,
                    O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC
                )
            }
            guard executableDescriptor >= 0 else {
                throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceExecutable
            }
            var executableInfo = stat()
            guard fstat(executableDescriptor, &executableInfo) == 0,
                  (executableInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
                  executableInfo.st_uid == getuid() else {
                close(executableDescriptor)
                throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceExecutable
            }
            self.appURL = appURL
            self.appDescriptor = appDescriptor
            self.appIdentity = Self.identity(appInfo)
            self.contents = contents
            self.macOS = macOS
            self.executableDescriptor = executableDescriptor
            self.executableIdentity = Self.identity(executableInfo)
        } catch {
            close(appDescriptor)
            throw error
        }
    }

    deinit {
        close(executableDescriptor)
        close(appDescriptor)
    }

    func requireCurrent() throws {
        var appPathInfo = stat()
        var appDescriptorInfo = stat()
        guard appURL.path.withCString({ lstat($0, &appPathInfo) }) == 0,
              fstat(appDescriptor, &appDescriptorInfo) == 0,
              Self.identity(appPathInfo) == appIdentity,
              Self.identity(appDescriptorInfo) == appIdentity,
              (appPathInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              appPathInfo.st_uid == getuid() else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
        }
        try contents.requireCurrent(parent: appDescriptor, name: "Contents")
        try macOS.requireCurrent(parent: contents.rawValue, name: "MacOS")
        var executablePathInfo = stat()
        var executableDescriptorInfo = stat()
        guard "Nusto".withCString({
            fstatat(macOS.rawValue, $0, &executablePathInfo, AT_SYMLINK_NOFOLLOW)
        }) == 0,
        fstat(executableDescriptor, &executableDescriptorInfo) == 0,
        Self.identity(executablePathInfo) == executableIdentity,
        Self.identity(executableDescriptorInfo) == executableIdentity,
        (executablePathInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
        executablePathInfo.st_uid == getuid() else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceExecutable
        }
    }

    func copyApp(to destinationParent: Int32, name: String) throws {
        var budget = D5DescriptorCopyBudget()
        try D5DescriptorTreeCopier.copyDirectory(
            source: appDescriptor,
            destinationParent: destinationParent,
            destinationName: name,
            depth: 0,
            budget: &budget
        )
    }

    private static func identity(_ info: stat) -> UpdateFilesystemIdentity {
        UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }

    private static func sameEntry(_ lhs: stat, _ rhs: stat) -> Bool {
        identity(lhs) == identity(rhs)
            && (lhs.st_mode & mode_t(S_IFMT)) == (rhs.st_mode & mode_t(S_IFMT))
            && lhs.st_uid == rhs.st_uid
    }
}

private struct D5DescriptorCopyBudget {
    var entries = 0
    var bytes: Int64 = 0

    mutating func recordEntry() throws {
        guard entries < 100_000 else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
        }
        entries += 1
    }

    mutating func recordBytes(_ count: Int64) throws {
        guard count >= 0, bytes <= 2_147_483_648 - count else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
        }
        bytes += count
    }
}

private enum D5DescriptorTreeCopier {
    static func copyDirectory(
        source: Int32,
        destinationParent: Int32,
        destinationName: String,
        depth: Int,
        budget: inout D5DescriptorCopyBudget
    ) throws {
        guard depth <= 64 else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
        }
        let initial = try ownedMetadata(source, kind: mode_t(S_IFDIR))
        let initialNames = try childNames(source)
        let mode = initial.st_mode & mode_t(0o777)
        guard destinationName.withCString({ mkdirat(destinationParent, $0, mode) }) == 0 else {
            throw D5EvidenceHarnessError.filesystem(errno)
        }
        let destination = destinationName.withCString {
            openat(
                destinationParent,
                $0,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            )
        }
        guard destination >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        defer { close(destination) }
        guard fchmod(destination, mode) == 0 else {
            throw D5EvidenceHarnessError.filesystem(errno)
        }
        for name in initialNames {
            try budget.recordEntry()
            try copyEntry(
                sourceParent: source,
                destinationParent: destination,
                name: name,
                depth: depth + 1,
                budget: &budget
            )
        }
        guard try childNames(source) == initialNames else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
        }
        let final = try ownedMetadata(source, kind: mode_t(S_IFDIR))
        guard stable(initial, final) else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
        }
        guard fsync(destination) == 0, fsync(destinationParent) == 0 else {
            throw D5EvidenceHarnessError.filesystem(errno)
        }
    }

    private static func copyEntry(
        sourceParent: Int32,
        destinationParent: Int32,
        name: String,
        depth: Int,
        budget: inout D5DescriptorCopyBudget
    ) throws {
        guard validName(name) else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
        }
        var metadata = stat()
        guard name.withCString({
            fstatat(sourceParent, $0, &metadata, AT_SYMLINK_NOFOLLOW)
        }) == 0,
        metadata.st_uid == getuid() else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
        }
        switch metadata.st_mode & mode_t(S_IFMT) {
        case mode_t(S_IFDIR):
            let source = name.withCString {
                openat(sourceParent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            guard source >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
            defer { close(source) }
            let opened = try ownedMetadata(source, kind: mode_t(S_IFDIR))
            guard stable(metadata, opened) else {
                throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
            }
            try copyDirectory(
                source: source,
                destinationParent: destinationParent,
                destinationName: name,
                depth: depth,
                budget: &budget
            )
            try requireStable(metadata, parent: sourceParent, name: name)
        case mode_t(S_IFREG):
            try copyRegular(
                sourceParent: sourceParent,
                destinationParent: destinationParent,
                name: name,
                metadata: metadata,
                budget: &budget
            )
        case mode_t(S_IFLNK):
            try copySymbolicLink(
                sourceParent: sourceParent,
                destinationParent: destinationParent,
                name: name,
                metadata: metadata
            )
        default:
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
        }
    }

    private static func copyRegular(
        sourceParent: Int32,
        destinationParent: Int32,
        name: String,
        metadata: stat,
        budget: inout D5DescriptorCopyBudget
    ) throws {
        let source = name.withCString {
            openat(sourceParent, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard source >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        defer { close(source) }
        let opened = try ownedMetadata(source, kind: mode_t(S_IFREG))
        guard stable(metadata, opened), opened.st_size >= 0 else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
        }
        try budget.recordBytes(opened.st_size)
        let destination = name.withCString {
            openat(
                destinationParent,
                $0,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                opened.st_mode & mode_t(0o777)
            )
        }
        guard destination >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        defer { close(destination) }
        guard fchmod(destination, opened.st_mode & mode_t(0o777)) == 0 else {
            throw D5EvidenceHarnessError.filesystem(errno)
        }
        var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
        var offset: off_t = 0
        while offset < opened.st_size {
            let count = pread(
                source,
                &buffer,
                min(buffer.count, Int(opened.st_size - offset)),
                offset
            )
            if count < 0, errno == EINTR { continue }
            guard count > 0 else {
                throw D5EvidenceHarnessError.filesystem(count == 0 ? EIO : errno)
            }
            var written = 0
            while written < count {
                let result = buffer.withUnsafeBytes { bytes in
                    write(destination, bytes.baseAddress!.advanced(by: written), count - written)
                }
                if result < 0, errno == EINTR { continue }
                guard result > 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
                written += result
            }
            offset += off_t(count)
        }
        guard fsync(destination) == 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        let final = try ownedMetadata(source, kind: mode_t(S_IFREG))
        guard stable(opened, final) else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
        }
        try requireStable(metadata, parent: sourceParent, name: name)
    }

    private static func copySymbolicLink(
        sourceParent: Int32,
        destinationParent: Int32,
        name: String,
        metadata: stat
    ) throws {
        var bytes = [UInt8](repeating: 0, count: Int(PATH_MAX) + 1)
        let count = name.withCString { readlinkat(sourceParent, $0, &bytes, bytes.count) }
        guard count > 0, count < bytes.count,
              let target = String(data: Data(bytes.prefix(count)), encoding: .utf8),
              !target.hasPrefix("/"),
              !target.split(separator: "/", omittingEmptySubsequences: false).contains("..") else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
        }
        try requireStable(metadata, parent: sourceParent, name: name)
        guard target.withCString({ targetPointer in
            name.withCString { namePointer in
                symlinkat(targetPointer, destinationParent, namePointer)
            }
        }) == 0 else {
            throw D5EvidenceHarnessError.filesystem(errno)
        }
    }

    fileprivate static func childNames(_ descriptor: Int32) throws -> [String] {
        let duplicate = openat(
            descriptor,
            ".",
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        guard duplicate >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        guard let directory = fdopendir(duplicate) else {
            let code = errno
            close(duplicate)
            throw D5EvidenceHarnessError.filesystem(code)
        }
        defer { closedir(directory) }
        var names: [String] = []
        errno = 0
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            guard name != ".", name != ".." else { continue }
            guard validName(name), names.count < 100_000 else {
                throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
            }
            names.append(name)
            errno = 0
        }
        guard errno == 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        return names.sorted()
    }

    private static func ownedMetadata(_ descriptor: Int32, kind: mode_t) throws -> stat {
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              metadata.st_uid == getuid(),
              metadata.st_mode & mode_t(S_IFMT) == kind else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
        }
        return metadata
    }

    private static func requireStable(_ expected: stat, parent: Int32, name: String) throws {
        var current = stat()
        guard name.withCString({
            fstatat(parent, $0, &current, AT_SYMLINK_NOFOLLOW)
        }) == 0,
        stable(expected, current) else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallSourceDirectory
        }
    }

    private static func stable(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev
            && lhs.st_ino == rhs.st_ino
            && lhs.st_gen == rhs.st_gen
            && lhs.st_mode == rhs.st_mode
            && lhs.st_uid == rhs.st_uid
            && lhs.st_size == rhs.st_size
            && lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec
            && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec
            && lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec
            && lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
    }

    private static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }
}


final class D5EvidenceDescriptorDirectory {
    static let sentinelKeys = [
        "workspace/sentinel.bin",
        "settings/sentinel.bin",
        "updates/unowned/sentinel.bin",
    ]

    let rawValue: Int32
    let identity: UpdateFilesystemIdentity

    private init(_ rawValue: Int32) throws {
        var info = stat()
        guard fstat(rawValue, &info) == 0,
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              info.st_uid == getuid() else {
            throw D5EvidenceHarnessError.invalidManifest
        }
        self.rawValue = rawValue
        self.identity = UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }
    deinit { close(rawValue) }

    static func open(parent: Int32, name: String) throws -> D5EvidenceDescriptorDirectory {
        let descriptor = name.withCString {
            openat(parent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        let directory: D5EvidenceDescriptorDirectory
        do {
            directory = try D5EvidenceDescriptorDirectory(descriptor)
        } catch {
            close(descriptor)
            throw error
        }
        try directory.requireOwnedDirectory()
        return directory
    }

    static func create(parent: Int32, name: String) throws -> D5EvidenceDescriptorDirectory {
        guard name.withCString({ mkdirat(parent, $0, mode_t(S_IRWXU)) }) == 0 else {
            throw D5EvidenceHarnessError.filesystem(errno)
        }
        guard fsync(parent) == 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        return try open(parent: parent, name: name)
    }

    func writeAndHash(name: String, data: Data) throws -> String {
        let descriptor = name.withCString {
            openat(rawValue, $0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(S_IRUSR | S_IWUSR))
        }
        guard descriptor >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        defer { close(descriptor) }
        var offset = 0
        while offset < data.count {
            let count = data.withUnsafeBytes { bytes in
                write(descriptor, bytes.baseAddress!.advanced(by: offset), data.count - offset)
            }
            if count > 0 { offset += count; continue }
            if count < 0, errno == EINTR { continue }
            throw D5EvidenceHarnessError.filesystem(errno)
        }
        guard fsync(descriptor) == 0, fsync(rawValue) == 0 else {
            throw D5EvidenceHarnessError.filesystem(errno)
        }
        return D5EvidenceDescriptorDirectory.digest(data)
    }

    func requireCurrent(parent: Int32, name: String) throws {
        try requireOwnedDirectory()
        var current = stat()
        guard name.withCString({
            fstatat(parent, $0, &current, AT_SYMLINK_NOFOLLOW)
        }) == 0,
        (current.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
        current.st_uid == getuid(),
        UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(current.st_dev)),
            inode: UInt64(current.st_ino)
        ) == identity else {
            throw D5EvidenceHarnessError.invalidManifest
        }
    }

    func hash(name: String) throws -> String {
        let descriptor = name.withCString {
            openat(rawValue, $0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw D5EvidenceHarnessError.filesystem(errno) }
        defer { close(descriptor) }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              metadata.st_uid == getuid(),
              metadata.st_size >= 0,
              metadata.st_size <= 1_048_576 else {
            throw D5EvidenceHarnessError.invalidManifest
        }
        var data = Data(count: Int(metadata.st_size))
        let dataCount = data.count
        var offset = 0
        while offset < dataCount {
            let count = data.withUnsafeMutableBytes { bytes in
                pread(descriptor, bytes.baseAddress!.advanced(by: offset), dataCount - offset, off_t(offset))
            }
            if count > 0 { offset += count; continue }
            if count < 0, errno == EINTR { continue }
            throw D5EvidenceHarnessError.filesystem(errno)
        }
        return Self.digest(data)
    }

    private func requireOwnedDirectory() throws {
        var metadata = stat()
        guard fstat(rawValue, &metadata) == 0,
              (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              metadata.st_uid == getuid() else {
            throw D5EvidenceHarnessError.invalidConfiguration
        }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
#endif
