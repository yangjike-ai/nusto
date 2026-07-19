// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.

#if D5_EVIDENCE_HARNESS
import Darwin
import CryptoKit
import Foundation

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
    private let sourceAppURL: URL

    init(sourceAppURL: URL) {
        self.sourceAppURL = sourceAppURL
    }

    func extractApp(from _: URL, version _: String, stagingRoot: URL) throws -> URL {
        let appURL = stagingRoot.appendingPathComponent("Nusto.app", isDirectory: true)
        try FileManager.default.copyItem(at: sourceAppURL, to: appURL)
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

final class D5RecordingZshInstallLauncher: UpdateInstallProcessLaunching, @unchecked Sendable {
    private(set) var launchedScriptURL: URL?
    private(set) var helperIdentity: UpdateProcessIdentity?
    private(set) var waitForExitCallCount = 0
    private var helper: D5EvidenceProcessGroupHelper?

    func launch(scriptURL: URL) throws -> any LaunchedUpdateHelper {
        guard launchedScriptURL == nil else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallHandoff
        }
        launchedScriptURL = scriptURL
        let helper = try D5EvidenceProcessGroupHelper.launch(scriptURL: scriptURL)
        self.helper = helper
        helperIdentity = helper.identity
        return helper
    }

    func waitForExit(timeout: Duration) async throws -> Int32 {
        waitForExitCallCount += 1
        guard let helper else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallHandoff
        }
        return try await helper.waitForExit(timeout: timeout)
    }

    func terminateAndReapIfNeeded() {
        guard let helper else { return }
        try? helper.terminateAndReap()
    }
}

final class D5EvidenceProcessGroupHelper: LaunchedUpdateHelper, @unchecked Sendable {
    let identity: UpdateProcessIdentity
    let processGroupID: Int32

    private let lock = NSLock()
    private var waitStatus: Int32?

    private init(identity: UpdateProcessIdentity) {
        self.identity = identity
        self.processGroupID = identity.pid
    }

    static func launch(scriptURL: URL) throws -> D5EvidenceProcessGroupHelper {
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else {
            throw D5EvidenceHarnessError.helperFailed
        }
        defer { posix_spawnattr_destroy(&attributes) }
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
            posix_spawn(&pid, $0, nil, &attributes, &argv, environ)
        }
        guard spawnResult == 0, pid > 0, getpgid(pid) == pid else {
            if pid > 0 { _ = Darwin.kill(pid, SIGKILL) }
            var status: Int32 = 0
            if pid > 0 { _ = waitpid(pid, &status, 0) }
            throw D5EvidenceHarnessError.helperFailed
        }
        for _ in 0..<100 {
            if let identity = UpdateProcessIdentity.lookup(pid: pid),
               getpgid(pid) == pid {
                return D5EvidenceProcessGroupHelper(identity: identity)
            }
            usleep(10_000)
        }
        _ = Darwin.kill(-pid, SIGKILL)
        var status: Int32 = 0
        _ = waitpid(pid, &status, 0)
        throw D5EvidenceHarnessError.processIdentityMismatch
    }

    func waitForExit(timeout: Duration) async throws -> Int32 {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        do {
            while clock.now < deadline {
                if let status = try reapIfExited() {
                    guard !groupExists() else {
                        try terminateAndReap()
                        throw D5EvidenceHarnessError.helperDidNotExit
                    }
                    return Self.exitCode(status)
                }
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(10))
            }
            try terminateAndReap()
            throw D5EvidenceHarnessError.helperDidNotExit
        } catch {
            try? terminateAndReap()
            throw error
        }
    }

    func terminate() {
        try? terminateAndReap()
    }

    func waitUntilExit() {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while clock.now < deadline {
            if (try? reapIfExited()) != nil { return }
            usleep(10_000)
        }
        try? terminateAndReap()
    }

    func terminateAndReap() throws {
        _ = try reapIfExited()
        if lock.withLock({ waitStatus != nil }) {
            if groupExists() {
                try signalGroup(SIGKILL)
                try waitForGroupExit(timeout: .seconds(1))
            }
            return
        }
        guard UpdateProcessIdentity.lookup(pid: identity.pid) == identity,
              getpgid(identity.pid) == processGroupID else {
            throw D5EvidenceHarnessError.processIdentityMismatch
        }
        try signalGroup(SIGTERM)
        let clock = ContinuousClock()
        let termDeadline = clock.now.advanced(by: .milliseconds(250))
        while clock.now < termDeadline, groupExists() {
            _ = try reapIfExited()
            usleep(10_000)
        }
        if groupExists() {
            try signalGroup(SIGKILL)
        }
        try waitForGroupExit(timeout: .seconds(1))
        try reapLeader(timeout: .seconds(1))
        guard UpdateProcessIdentity.lookup(pid: identity.pid) == nil,
              !groupExists() else {
            throw D5EvidenceHarnessError.processDidNotTerminate
        }
    }

    private func signalGroup(_ signal: Int32) throws {
        if !lock.withLock({ waitStatus != nil }) {
            guard UpdateProcessIdentity.lookup(pid: identity.pid) == identity,
                  getpgid(identity.pid) == processGroupID else {
                throw D5EvidenceHarnessError.processIdentityMismatch
            }
        }
        guard Darwin.kill(-processGroupID, signal) == 0 || errno == ESRCH else {
            throw D5EvidenceHarnessError.filesystem(errno)
        }
    }

    private func groupExists() -> Bool {
        errno = 0
        return Darwin.kill(-processGroupID, 0) == 0 || errno == EPERM
    }

    private func waitForGroupExit(timeout: Duration) throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            _ = try reapIfExited()
            if !groupExists() { return }
            usleep(10_000)
        }
        throw D5EvidenceHarnessError.processDidNotTerminate
    }

    private func reapLeader(timeout: Duration) throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if try reapIfExited() != nil { return }
            usleep(10_000)
        }
        throw D5EvidenceHarnessError.processDidNotTerminate
    }

    private func reapIfExited() throws -> Int32? {
        try lock.withLock {
            if let waitStatus { return waitStatus }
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
                        default: residualClass = nil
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
            return .init(values)
        }
    }

    private static func classifyRoot(
        _ name: String
    ) -> D5EvidenceResult.ResidualClass? {
        if name == ".transaction-lock" { return .canonicalLock }
        if canonicalPrefixedUUID(name, prefix: ".transaction-retired-") { return .retiredLock }
        if canonicalPrefixedUUID(name, prefix: ".transaction-candidate-") { return .candidateLock }
        if name == ".transaction-candidates.json" || name == ".transaction-candidates.json.tmp" {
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

    private static func childNames(_ descriptor: Int32) throws -> [String] {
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
        try FileManager.default.copyItem(at: sourceAppURL, to: currentAppURL)
        try sourceBinding.requireCurrent()
        try configuration.withRunRootFileDescriptor {
            try destinationBinding.0.requireCurrent(parent: $0, name: "Current")
        }
        try configuration.requireCurrentAuthority()

        let dummy = try D5ExactSleepProcess.spawn()
        defer { dummy.killAndReapIfNeeded() }
        let launcher = suppliedLauncher ?? D5RecordingZshInstallLauncher()
        defer { launcher.terminateAndReapIfNeeded() }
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
            }
        )
        let environment = try D5EvidenceControllerEnvironment(
            configuration: configuration,
            ownerIdentity: app.processIdentity,
            downloader: D5DeterministicDownloader(),
            extractor: D5CopyingExtractor(sourceAppURL: sourceAppURL),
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
            appTerminationRequested && launcher.launchedScriptURL != nil
        }
        guard launcher.launchedScriptURL?.standardizedFileURL
                == manifest.installerScriptURL.standardizedFileURL,
              launcher.helperIdentity != nil else {
            throw D5EvidenceHarnessError.invalidSuccessfulInstallHandoff
        }
        try await afterHelperLaunch(launcher)
        try dummy.terminateAndReap()
        guard try await launcher.waitForExit(timeout: timeout) == 0,
              let helperIdentity = launcher.helperIdentity,
              UpdateProcessIdentity.lookup(pid: helperIdentity.pid) == nil else {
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
        let residuals = try D5ManagedResidualScanner.measure(configuration: configuration)
        guard residuals.all.count == D5EvidenceResult.ResidualClass.allCases.count,
              residuals.all.values.allSatisfy({ $0.count == 0 && $0.bytes == 0 }),
              FileManager.default.fileExists(atPath: currentAppURL.path),
              !FileManager.default.fileExists(atPath: ready.stagedAppURL.path) else {
            let summary = residuals.all
                .sorted { $0.key.rawValue < $1.key.rawValue }
                .map { "\($0.key.rawValue)=\($0.value.count):\($0.value.bytes)" }
                .joined(separator: ",")
            throw D5EvidenceHarnessError.successfulInstallResidual(
                "\(summary),current=\(FileManager.default.fileExists(atPath: currentAppURL.path)),"
                    + "staged=\(FileManager.default.fileExists(atPath: ready.stagedAppURL.path))"
            )
        }
        try configuration.requireCurrentAuthority()
        return makeResult(
            configuration: configuration,
            app: app,
            status: .success,
            transactionID: manifest.transactionID,
            targetProcessIdentity: dummy.identity,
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
        enum Publication: Equatable { case callerPublishes, alreadyPublished }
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
        now: Date = Date()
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
                return .init(
                    result: try await runSuccessfulInstall(
                        configuration: configuration,
                        app: resolvedApp,
                        sourceAppURL: sourceAppURL
                    ),
                    publication: .callerPublishes
                )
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
