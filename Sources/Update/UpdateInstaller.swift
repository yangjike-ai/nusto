import AppKit
import Darwin
import Foundation

struct UpdateInstallHealthConfirmationRequest: Equatable, Sendable {
    static let argument = "--internal-confirm-update-launch"
    static let markerName = ".install-health.json"

    let root: URL
    let transactionID: UUID
    let token: UUID

    static func parse(arguments: [String]) -> Self? {
        guard arguments.count == 5,
              arguments[1] == argument,
              arguments[2].hasPrefix("/"),
              let transactionID = UUID(uuidString: arguments[3]),
              transactionID.uuidString == arguments[3],
              let token = UUID(uuidString: arguments[4]),
              token.uuidString == arguments[4] else {
            return nil
        }
        return Self(
            root: URL(
                fileURLWithPath: arguments[2],
                isDirectory: true
            ).standardizedFileURL,
            transactionID: transactionID,
            token: token
        )
    }
}

struct UpdateInstallHealthMarker: Codable, Equatable, Sendable {
    let transactionID: UUID
    let token: UUID
    let targetVersion: String
    let processIdentity: UpdateProcessIdentity

    func matches(
        transactionID: UUID,
        token: UUID,
        targetVersion: String,
        processID: Int32
    ) -> Bool {
        self.transactionID == transactionID
            && self.token == token
            && self.targetVersion == targetVersion
            && processIdentity.pid == processID
    }
}

enum UpdateInstallHelperWaitOutcome: Equatable, Sendable {
    case finished
    case timedOutStillLive
}

enum UpdateInstallHealthConfirmation {
    static func confirmIfRequested(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        currentVersion: String? = Bundle.main.infoDictionary?[
            "CFBundleShortVersionString"
        ] as? String,
        processIdentity: UpdateProcessIdentity? = UpdateProcessIdentity.current()
    ) -> Bool {
        guard let request = UpdateInstallHealthConfirmationRequest.parse(
            arguments: arguments
        ),
        let currentVersion,
        let processIdentity else {
            return false
        }
        return confirm(
            request: request,
            currentVersion: currentVersion,
            processIdentity: processIdentity
        )
    }

    static func waitForInstallerToFinishIfRequested(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        attempts: Int = 350,
        intervalNanoseconds: UInt64 = 200_000_000
    ) async -> UpdateInstallHelperWaitOutcome {
        guard let request = UpdateInstallHealthConfirmationRequest.parse(
            arguments: arguments
        ) else {
            return .finished
        }
        for _ in 0..<attempts {
            guard installingHelperIsLive(request: request) else {
                return .finished
            }
            try? await Task.sleep(nanoseconds: intervalNanoseconds)
        }
        return installingHelperIsLive(request: request)
            ? .timedOutStillLive
            : .finished
    }

    static func confirm(
        request: UpdateInstallHealthConfirmationRequest,
        currentVersion: String,
        processIdentity: UpdateProcessIdentity
    ) -> Bool {
        let transactionRoot = request.root.appendingPathComponent(
            request.transactionID.uuidString,
            isDirectory: true
        )
        let lockRoot = request.root.appendingPathComponent(
            ".transaction-lock",
            isDirectory: true
        )
        let manifestURL = lockRoot.appendingPathComponent("manifest.json")
        guard let rootIdentity = filesystemIdentity(
            at: request.root,
            expectedKind: mode_t(S_IFDIR)
        ),
        let transactionIdentity = filesystemIdentity(
            at: transactionRoot,
            expectedKind: mode_t(S_IFDIR)
        ),
        let lockIdentity = filesystemIdentity(
            at: lockRoot,
            expectedKind: mode_t(S_IFDIR)
        ),
        filesystemIdentity(
            at: manifestURL,
            expectedKind: mode_t(S_IFREG)
        ) != nil,
        let data = try? UpdateInstallManifestPublisher.readProtocolFile(
            at: manifestURL,
            maximumLength: 1_048_576
        ),
        let manifest = try? JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: data
        ),
        manifest.phase == .installing,
        manifest.transactionID == request.transactionID,
        manifest.installHandoffToken == request.token,
        manifest.targetVersion == currentVersion,
        manifest.downloadRoot.standardizedFileURL
            == transactionRoot.standardizedFileURL,
        manifest.transactionRootIdentity == transactionIdentity,
        manifest.installUpdatesRootIdentity == rootIdentity,
        manifest.installCanonicalLockIdentity == lockIdentity,
        UpdateProcessIdentity.lookup(pid: manifest.owner.pid) == manifest.owner else {
            return false
        }

        let marker = UpdateInstallHealthMarker(
            transactionID: request.transactionID,
            token: request.token,
            targetVersion: currentVersion,
            processIdentity: processIdentity
        )
        guard let encoded = try? JSONEncoder().encode(marker) else {
            return false
        }
        let transactionDescriptor = transactionRoot.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard transactionDescriptor >= 0 else { return false }
        defer { _ = Darwin.close(transactionDescriptor) }

        let markerDescriptor = UpdateInstallHealthConfirmationRequest.markerName.withCString {
            Darwin.openat(
                transactionDescriptor,
                $0,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                S_IRUSR | S_IWUSR
            )
        }
        guard markerDescriptor >= 0 else { return false }
        defer { _ = Darwin.close(markerDescriptor) }

        do {
            try encoded.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let written = Darwin.write(
                        markerDescriptor,
                        bytes.baseAddress!.advanced(by: offset),
                        bytes.count - offset
                    )
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw POSIXInstallerFailure(code: errno)
                    }
                    guard written > 0 else {
                        throw POSIXInstallerFailure(code: EIO)
                    }
                    offset += written
                }
            }
            guard Darwin.fsync(markerDescriptor) == 0,
                  Darwin.fsync(transactionDescriptor) == 0,
                  filesystemIdentity(
                    at: request.root,
                    expectedKind: mode_t(S_IFDIR)
                  ) == rootIdentity,
                  filesystemIdentity(
                    at: transactionRoot,
                    expectedKind: mode_t(S_IFDIR)
                  ) == transactionIdentity,
                  filesystemIdentity(
                    at: lockRoot,
                    expectedKind: mode_t(S_IFDIR)
                  ) == lockIdentity else {
                return false
            }
            return true
        } catch {
            return false
        }
    }

    private static func filesystemIdentity(
        at url: URL,
        expectedKind: mode_t
    ) -> UpdateFilesystemIdentity? {
        var info = stat()
        guard url.path.withCString({ Darwin.lstat($0, &info) }) == 0,
              info.st_uid == getuid(),
              info.st_mode & mode_t(S_IFMT) == expectedKind else {
            return nil
        }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }

    private static func installingHelperIsLive(
        request: UpdateInstallHealthConfirmationRequest
    ) -> Bool {
        let manifestURL = request.root.appendingPathComponent(
            ".transaction-lock/manifest.json"
        )
        guard let data = try? UpdateInstallManifestPublisher.readProtocolFile(
            at: manifestURL,
            maximumLength: 1_048_576
        ),
              let manifest = try? JSONDecoder().decode(
                UpdateTransactionManifest.self,
                from: data
              ),
              [.installing, .failed, .finished].contains(manifest.phase),
              manifest.transactionID == request.transactionID,
              manifest.installHandoffToken == request.token else {
            return false
        }
        switch LiveUpdateProcessIdentityChecker().status(for: manifest.owner.pid) {
        case .live(let identity):
            return identity == manifest.owner
        case .absent:
            return false
        case .unknown:
            // A transient inability to inspect the helper is not proof that it
            // has exited. Keep the candidate waiting rather than racing the
            // helper's final namespace and manifest mutations.
            return true
        }
    }
}

struct UpdateInstallAppSwapRequest: Equatable, Sendable {
    static let argument = "--internal-swap-update-apps"
    static let recoveryArgument = "--internal-recover-update-apps"

    let root: URL
    let transactionID: UUID
    let token: UUID
    let helperPID: Int32
    let currentAppURL: URL
    let stagedAppURL: URL
    let expectedCurrentIdentity: UpdateFilesystemIdentity
    let expectedStagedIdentity: UpdateFilesystemIdentity
    let isOrphanRecovery: Bool

    init(
        root: URL,
        transactionID: UUID,
        token: UUID,
        helperPID: Int32,
        currentAppURL: URL,
        stagedAppURL: URL,
        expectedCurrentIdentity: UpdateFilesystemIdentity,
        expectedStagedIdentity: UpdateFilesystemIdentity,
        isOrphanRecovery: Bool = false
    ) {
        self.root = root
        self.transactionID = transactionID
        self.token = token
        self.helperPID = helperPID
        self.currentAppURL = currentAppURL
        self.stagedAppURL = stagedAppURL
        self.expectedCurrentIdentity = expectedCurrentIdentity
        self.expectedStagedIdentity = expectedStagedIdentity
        self.isOrphanRecovery = isOrphanRecovery
    }

    static func parse(arguments: [String], token: UUID) -> Self? {
        guard arguments.count == 9,
              arguments[1] == argument || arguments[1] == recoveryArgument,
              arguments[2].hasPrefix("/"),
              let transactionID = UUID(uuidString: arguments[3]),
              transactionID.uuidString == arguments[3],
              let helperPID = Int32(arguments[4]),
              helperPID > 0,
              arguments[5].hasPrefix("/"),
              arguments[6].hasPrefix("/"),
              let currentIdentity = identity(arguments[7]),
              let stagedIdentity = identity(arguments[8]) else {
            return nil
        }
        return Self(
            root: URL(fileURLWithPath: arguments[2], isDirectory: true).standardizedFileURL,
            transactionID: transactionID,
            token: token,
            helperPID: helperPID,
            currentAppURL: URL(
                fileURLWithPath: arguments[5],
                isDirectory: true
            ).standardizedFileURL,
            stagedAppURL: URL(
                fileURLWithPath: arguments[6],
                isDirectory: true
            ).standardizedFileURL,
            expectedCurrentIdentity: currentIdentity,
            expectedStagedIdentity: stagedIdentity,
            isOrphanRecovery: arguments[1] == recoveryArgument
        )
    }

    private static func identity(_ value: String) -> UpdateFilesystemIdentity? {
        let fields = value.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 2,
              let device = UInt64(fields[0]),
              let inode = UInt64(fields[1]),
              device != 0,
              inode != 0 else {
            return nil
        }
        return UpdateFilesystemIdentity(device: device, inode: inode)
    }
}

final class UpdateInstallAppSwapCommand {
    private let request: UpdateInstallAppSwapRequest
    private let runningBundleURL: URL

    init(
        request: UpdateInstallAppSwapRequest,
        runningBundleURL: URL = Bundle.main.bundleURL
    ) {
        self.request = request
        self.runningBundleURL = runningBundleURL.standardizedFileURL
    }

    func run() -> Int32 {
        do {
            try perform()
            return 0
        } catch {
            UpdateDiagnosticsLog.install(
                "swap-update-apps failed (orphanRecovery=\(request.isOrphanRecovery)): \(error.localizedDescription)",
                root: request.root
            )
            return 1
        }
    }

    private func perform() throws {
        let lockRoot = request.root.appendingPathComponent(
            ".transaction-lock",
            isDirectory: true
        )
        let manifestURL = lockRoot.appendingPathComponent("manifest.json")
        let requiredStagedURL: URL
        guard let rootIdentity = identity(at: request.root, kind: mode_t(S_IFDIR)),
              let lockIdentity = identity(at: lockRoot, kind: mode_t(S_IFDIR)),
              identity(at: manifestURL, kind: mode_t(S_IFREG)) != nil,
              let data = try? UpdateInstallManifestPublisher.readProtocolFile(
                at: manifestURL,
                maximumLength: 1_048_576
              ),
              let manifest = try? JSONDecoder().decode(
                UpdateTransactionManifest.self,
                from: data
              ),
              manifest.phase == .installing,
              manifest.transactionID == request.transactionID,
              manifest.installHandoffToken == request.token,
              manifest.owner.pid == request.helperPID,
              let storedRootIdentity = manifest.installUpdatesRootIdentity,
              let storedLockIdentity = manifest.installCanonicalLockIdentity,
              let stagedIdentity = manifest.stagedAppIdentity,
              let originalIdentity = manifest.installOriginalAppIdentity else {
            throw POSIXInstallerFailure(
                code: EPERM,
                reason: "swap precondition failed (root/lock/manifest/handoff/owner/identity)"
            )
        }
        let allowsIdentityRemap = request.isOrphanRecovery
            && UpdateInstallIdentityDrift.allowsRemap(
                root: request.root,
                actualRootIdentity: rootIdentity,
                storedRootIdentity: storedRootIdentity
            )
        guard storedRootIdentity == rootIdentity || allowsIdentityRemap,
              storedLockIdentity == lockIdentity
                || allowsIdentityRemap
                    && storedLockIdentity.inode == lockIdentity.inode else {
            throw POSIXInstallerFailure(
                code: ESTALE,
                reason: "updates root or canonical lock identity mismatch"
            )
        }
        let effectiveStagedIdentity = UpdateInstallIdentityDrift.remap(
            stagedIdentity,
            toDevice: rootIdentity.device,
            when: allowsIdentityRemap
        )
        let effectiveOriginalIdentity = UpdateInstallIdentityDrift.remap(
            originalIdentity,
            toDevice: rootIdentity.device,
            when: allowsIdentityRemap
        )
        let helperAuthorityIsValid: Bool
        switch LiveUpdateProcessIdentityChecker().status(for: request.helperPID) {
        case .live(let identity):
            helperAuthorityIsValid = request.isOrphanRecovery
                ? identity != manifest.owner
                : identity == manifest.owner
        case .absent:
            helperAuthorityIsValid = request.isOrphanRecovery
        case .unknown:
            helperAuthorityIsValid = false
        }
        guard helperAuthorityIsValid else {
            throw POSIXInstallerFailure(
                code: EPERM,
                reason: "helper process authority invalid (owner not live/identity mismatch)"
            )
        }
        requiredStagedURL = manifest.stagingRoot.appendingPathComponent(
            "Nusto.app",
            isDirectory: true
        ).standardizedFileURL
        guard request.stagedAppURL == requiredStagedURL,
              request.expectedCurrentIdentity.device
                == request.expectedStagedIdentity.device,
              request.expectedCurrentIdentity
                != request.expectedStagedIdentity,
              identity(
                at: request.currentAppURL,
                kind: mode_t(S_IFDIR)
              ) == request.expectedCurrentIdentity,
              identity(
                at: request.stagedAppURL,
                kind: mode_t(S_IFDIR)
              ) == request.expectedStagedIdentity else {
            throw POSIXInstallerFailure(
                code: ESTALE,
                reason: "current/staged app identity mismatch"
            )
        }

        let isInitialSwap = runningBundleURL == request.currentAppURL
            && request.expectedCurrentIdentity == effectiveOriginalIdentity
            && request.expectedStagedIdentity == effectiveStagedIdentity
            && manifest.phase == .installing
            && !manifest.installHealthConfirmed
        let isRollbackSwap = runningBundleURL == request.stagedAppURL
            && request.expectedCurrentIdentity == effectiveStagedIdentity
            && request.expectedStagedIdentity == effectiveOriginalIdentity
        guard isInitialSwap || isRollbackSwap,
              !request.isOrphanRecovery || isRollbackSwap,
              !request.isOrphanRecovery || !manifest.installHealthConfirmed,
              identity(
                at: runningBundleURL,
                kind: mode_t(S_IFDIR)
              ) != effectiveStagedIdentity else {
            throw POSIXInstallerFailure(
                code: EPERM,
                reason: "swap classification failed (not initial-swap nor rollback)"
            )
        }

        let currentParentURL = request.currentAppURL.deletingLastPathComponent()
        let stagedParentURL = request.stagedAppURL.deletingLastPathComponent()
        let currentParent = try openDirectory(currentParentURL)
        defer { _ = Darwin.close(currentParent) }
        let stagedParent = try openDirectory(stagedParentURL)
        defer { _ = Darwin.close(stagedParent) }
        guard try entryIdentity(
            parent: currentParent,
            name: request.currentAppURL.lastPathComponent
        ) == request.expectedCurrentIdentity,
        try entryIdentity(
            parent: stagedParent,
            name: request.stagedAppURL.lastPathComponent
        ) == request.expectedStagedIdentity else {
            throw POSIXInstallerFailure(
                code: ESTALE,
                reason: "parent directory entry identity mismatch"
            )
        }

        let swapped = request.currentAppURL.lastPathComponent.withCString { currentName in
            request.stagedAppURL.lastPathComponent.withCString { stagedName in
                Darwin.renameatx_np(
                    currentParent,
                    currentName,
                    stagedParent,
                    stagedName,
                    UInt32(RENAME_SWAP)
                )
            }
        }
        guard swapped == 0,
              try entryIdentity(
                parent: currentParent,
                name: request.currentAppURL.lastPathComponent
              ) == request.expectedStagedIdentity,
              try entryIdentity(
                parent: stagedParent,
                name: request.stagedAppURL.lastPathComponent
              ) == request.expectedCurrentIdentity,
              Darwin.fsync(currentParent) == 0,
              Darwin.fsync(stagedParent) == 0 else {
            throw POSIXInstallerFailure(
                code: errno == 0 ? EIO : errno,
                reason: "renameatx_np(RENAME_SWAP) or post-swap verification failed"
            )
        }
        if isRollbackSwap {
            let finished = UpdateInstallManifestPublisher.terminalized(
                manifest
            )
            try UpdateInstallManifestPublisher.publish(
                finished,
                replacing: manifest,
                in: lockRoot,
                expectedLockIdentity: lockIdentity
            )
        }
    }

    private func openDirectory(_ url: URL) throws -> Int32 {
        let descriptor = url.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0,
              try descriptorIdentity(descriptor, kind: mode_t(S_IFDIR)) != nil else {
            if descriptor >= 0 { _ = Darwin.close(descriptor) }
            throw POSIXInstallerFailure(
                code: errno == 0 ? EPERM : errno,
                reason: "open parent directory failed: \(url.path)"
            )
        }
        return descriptor
    }

    private func entryIdentity(parent: Int32, name: String) throws -> UpdateFilesystemIdentity {
        var info = stat()
        let result = name.withCString {
            Darwin.fstatat(parent, $0, &info, AT_SYMLINK_NOFOLLOW)
        }
        guard result == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else {
            throw POSIXInstallerFailure(
                code: errno == 0 ? EPERM : errno,
                reason: "stat directory entry failed: \(name)"
            )
        }
        return filesystemIdentity(info)
    }

    private func identity(at url: URL, kind: mode_t) -> UpdateFilesystemIdentity? {
        var info = stat()
        guard url.path.withCString({ Darwin.lstat($0, &info) }) == 0,
              info.st_mode & mode_t(S_IFMT) == kind else {
            return nil
        }
        return filesystemIdentity(info)
    }

    // Parent directories must NOT be pinned to the current uid: /Applications
    // is root:admin (group-writable) in the standard layout, so the swap must
    // work for non-owner admins too. The kernel enforces the actual write
    // permission on the rename; the pre/post identity comparisons still pin
    // exactly which directories are exchanged.
    private func descriptorIdentity(
        _ descriptor: Int32,
        kind: mode_t
    ) throws -> UpdateFilesystemIdentity? {
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0 else {
            throw POSIXInstallerFailure(code: errno)
        }
        guard info.st_mode & mode_t(S_IFMT) == kind else {
            return nil
        }
        return filesystemIdentity(info)
    }

    private func filesystemIdentity(_ info: stat) -> UpdateFilesystemIdentity {
        UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }
}

struct UpdateInstallCompletionRequest: Equatable, Sendable {
    static let argument = "--internal-complete-update-install"

    let root: URL
    let transactionID: UUID
    let token: UUID
    let helperPID: Int32
    let launchedPID: Int32

    static func parse(arguments: [String], token: UUID) -> Self? {
        guard arguments.count == 6,
              arguments[1] == argument,
              arguments[2].hasPrefix("/"),
              let transactionID = UUID(uuidString: arguments[3]),
              transactionID.uuidString == arguments[3],
              let helperPID = Int32(arguments[4]),
              helperPID > 0,
              let launchedPID = Int32(arguments[5]),
              launchedPID > 0 else {
            return nil
        }
        return Self(
            root: URL(
                fileURLWithPath: arguments[2],
                isDirectory: true
            ).standardizedFileURL,
            transactionID: transactionID,
            token: token,
            helperPID: helperPID,
            launchedPID: launchedPID
        )
    }
}

final class UpdateInstallCompletionCommand {
    private let request: UpdateInstallCompletionRequest
    private let runningBundleURL: URL

    init(
        request: UpdateInstallCompletionRequest,
        runningBundleURL: URL = Bundle.main.bundleURL
    ) {
        self.request = request
        self.runningBundleURL = runningBundleURL.standardizedFileURL
    }

    func run() -> Int32 {
        do {
            try perform()
            return 0
        } catch {
            UpdateDiagnosticsLog.install(
                "complete-update-install failed: \(error.localizedDescription)",
                root: request.root
            )
            return 1
        }
    }

    private func perform() throws {
        let lockRoot = request.root.appendingPathComponent(
            ".transaction-lock",
            isDirectory: true
        )
        let manifestURL = lockRoot.appendingPathComponent("manifest.json")
        let transactionRoot = request.root.appendingPathComponent(
            request.transactionID.uuidString,
            isDirectory: true
        )
        let markerURL = transactionRoot.appendingPathComponent(
            UpdateInstallHealthConfirmationRequest.markerName
        )
        guard let rootIdentity = identity(at: request.root, kind: mode_t(S_IFDIR)),
              let lockIdentity = identity(at: lockRoot, kind: mode_t(S_IFDIR)),
              identity(at: manifestURL, kind: mode_t(S_IFREG)) != nil,
              identity(at: markerURL, kind: mode_t(S_IFREG)) != nil,
              let manifestData = try? UpdateInstallManifestPublisher.readProtocolFile(
                at: manifestURL,
                maximumLength: 1_048_576
              ),
              var manifest = try? JSONDecoder().decode(
                UpdateTransactionManifest.self,
                from: manifestData
              ),
              let markerData = try? UpdateInstallManifestPublisher.readProtocolFile(
                at: markerURL,
                maximumLength: 16_384
              ),
              let marker = try? JSONDecoder().decode(
                UpdateInstallHealthMarker.self,
                from: markerData
              ),
              manifest.phase == .installing,
              manifest.transactionID == request.transactionID,
              manifest.installHandoffToken == request.token,
              manifest.owner.pid == request.helperPID,
              UpdateProcessIdentity.lookup(pid: request.helperPID) == manifest.owner,
              manifest.installUpdatesRootIdentity == rootIdentity,
              manifest.installCanonicalLockIdentity == lockIdentity,
              let stagedIdentity = manifest.stagedAppIdentity,
              identity(at: runningBundleURL, kind: mode_t(S_IFDIR)) == stagedIdentity,
              marker.matches(
                transactionID: request.transactionID,
                token: request.token,
                targetVersion: manifest.targetVersion,
                processID: request.launchedPID
              ),
              UpdateProcessIdentity.lookup(pid: request.launchedPID)
                == marker.processIdentity else {
            throw POSIXInstallerFailure(code: EPERM)
        }

        let original = manifest
        manifest.installHealthConfirmed = true
        manifest.updatedAt = Date()
        try UpdateInstallManifestPublisher.publish(
            manifest,
            replacing: original,
            in: lockRoot,
            expectedLockIdentity: lockIdentity
        )
    }

    private func identity(at url: URL, kind: mode_t) -> UpdateFilesystemIdentity? {
        var info = stat()
        guard url.path.withCString({ Darwin.lstat($0, &info) }) == 0,
              info.st_uid == getuid(),
              info.st_mode & mode_t(S_IFMT) == kind else {
            return nil
        }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }
}

private enum UpdateInstallManifestPublisher {
    static func terminalized(
        _ manifest: UpdateTransactionManifest
    ) -> UpdateTransactionManifest {
        var terminal = manifest
        terminal.phase = .finished
        terminal.leaseGeneration = UUID()
        terminal.installHandoffToken = nil
        terminal.transactionRootIdentity = nil
        terminal.stagingRootIdentity = nil
        terminal.stagedAppIdentity = nil
        terminal.installOriginalAppIdentity = nil
        terminal.installHealthConfirmed = false
        terminal.installerScriptIdentity = nil
        terminal.installUpdatesRootIdentity = nil
        terminal.installCanonicalLockIdentity = nil
        terminal.installLockRetirementDestination = nil
        terminal.hasCarriedQuarantineRecords = false
        terminal.updatedAt = Date()
        return terminal
    }

    static func publish(
        _ manifest: UpdateTransactionManifest,
        replacing expected: UpdateTransactionManifest,
        in lockRoot: URL,
        expectedLockIdentity: UpdateFilesystemIdentity
    ) throws {
        let directory = lockRoot.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard directory >= 0 else {
            throw POSIXInstallerFailure(code: errno)
        }
        defer { _ = Darwin.close(directory) }
        guard descriptorIdentity(directory) == expectedLockIdentity else {
            throw POSIXInstallerFailure(code: ESTALE)
        }

        let currentData = try readFile(
            named: "manifest.json",
            from: directory
        )
        guard try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: currentData
        ) == expected else {
            throw POSIXInstallerFailure(code: ESTALE)
        }
        let encoded = try JSONEncoder().encode(manifest)
        let temporaryName = ".manifest-\(UUID().uuidString)"
        let temporary = temporaryName.withCString {
            Darwin.openat(
                directory,
                $0,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                S_IRUSR | S_IWUSR
            )
        }
        guard temporary >= 0 else {
            throw POSIXInstallerFailure(code: errno)
        }
        var keepTemporary = true
        defer {
            _ = Darwin.close(temporary)
            if keepTemporary {
                _ = temporaryName.withCString {
                    Darwin.unlinkat(directory, $0, 0)
                }
            }
        }
        try write(encoded, to: temporary)
        guard Darwin.fsync(temporary) == 0,
              try readFile(named: "manifest.json", from: directory) == currentData,
              descriptorIdentity(directory) == expectedLockIdentity else {
            throw POSIXInstallerFailure(code: errno == 0 ? ESTALE : errno)
        }
        let replaced = temporaryName.withCString { temporaryName in
            "manifest.json".withCString { manifestName in
                Darwin.renameat(directory, temporaryName, directory, manifestName)
            }
        }
        guard replaced == 0,
              Darwin.fsync(directory) == 0,
              try readFile(named: "manifest.json", from: directory) == encoded else {
            throw POSIXInstallerFailure(code: errno == 0 ? EIO : errno)
        }
        keepTemporary = false
    }

    static func readProtocolFile(
        at url: URL,
        maximumLength: Int
    ) throws -> Data {
        let parent = url.deletingLastPathComponent().path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard parent >= 0 else {
            throw POSIXInstallerFailure(code: errno)
        }
        defer { _ = Darwin.close(parent) }
        return try readFile(
            named: url.lastPathComponent,
            from: parent,
            maximumLength: maximumLength
        )
    }

    private static func readFile(
        named name: String,
        from directory: Int32,
        maximumLength: Int = 1_048_576
    ) throws -> Data {
        let descriptor = name.withCString {
            Darwin.openat(
                directory,
                $0,
                O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC
            )
        }
        guard descriptor >= 0 else {
            throw POSIXInstallerFailure(code: errno)
        }
        defer { _ = Darwin.close(descriptor) }
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0,
              info.st_uid == getuid(),
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_size > 0,
              info.st_size <= maximumLength else {
            throw POSIXInstallerFailure(code: errno == 0 ? EPERM : errno)
        }
        var data = Data(count: Int(info.st_size))
        let count = data.count
        var offset = 0
        while offset < count {
            let readCount = data.withUnsafeMutableBytes { bytes in
                Darwin.pread(
                    descriptor,
                    bytes.baseAddress!.advanced(by: offset),
                    count - offset,
                    off_t(offset)
                )
            }
            if readCount > 0 {
                offset += readCount
            } else if readCount < 0, errno == EINTR {
                continue
            } else {
                throw POSIXInstallerFailure(code: errno == 0 ? EIO : errno)
            }
        }
        var extra: UInt8 = 0
        guard Darwin.pread(descriptor, &extra, 1, off_t(count)) == 0 else {
            throw POSIXInstallerFailure(code: ESTALE)
        }
        return data
    }

    private static func write(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(
                    descriptor,
                    bytes.baseAddress!.advanced(by: offset),
                    bytes.count - offset
                )
                if written > 0 {
                    offset += written
                } else if written < 0, errno == EINTR {
                    continue
                } else {
                    throw POSIXInstallerFailure(code: errno == 0 ? EIO : errno)
                }
            }
        }
    }

    private static func descriptorIdentity(
        _ descriptor: Int32
    ) -> UpdateFilesystemIdentity? {
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0,
              info.st_uid == getuid(),
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else {
            return nil
        }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }
}

enum UpdateInterruptedInstallRecoveryResult: Equatable, Sendable {
    case continueStartup
    case exitAfterRelaunch
    case blocked
}

struct UpdateDeferredRelaunchRequest: Equatable, Sendable {
    static let argument = "--internal-relaunch-after-update-recovery"

    let parent: UpdateProcessIdentity
    let appURL: URL
    let expectedAppIdentity: UpdateFilesystemIdentity

    static func parse(arguments: [String]) -> Self? {
        guard arguments.count == 7,
              arguments[1] == argument,
              let pid = Int32(arguments[2]), pid > 0,
              let seconds = UInt64(arguments[3]),
              let microseconds = UInt64(arguments[4]),
              microseconds < 1_000_000,
              arguments[5].hasPrefix("/"),
              let expected = parseIdentity(arguments[6]) else {
            return nil
        }
        return Self(
            parent: UpdateProcessIdentity(
                pid: pid,
                startSeconds: seconds,
                startMicroseconds: microseconds
            ),
            appURL: URL(
                fileURLWithPath: arguments[5],
                isDirectory: true
            ).standardizedFileURL,
            expectedAppIdentity: expected
        )
    }

    var arguments: [String] {
        [
            Self.argument,
            String(parent.pid),
            String(parent.startSeconds),
            String(parent.startMicroseconds),
            appURL.path,
            "\(expectedAppIdentity.device):\(expectedAppIdentity.inode)",
        ]
    }

    private static func parseIdentity(
        _ value: String
    ) -> UpdateFilesystemIdentity? {
        let fields = value.split(
            separator: ":",
            omittingEmptySubsequences: false
        )
        guard fields.count == 2,
              let device = UInt64(fields[0]), device != 0,
              let inode = UInt64(fields[1]), inode != 0 else {
            return nil
        }
        return UpdateFilesystemIdentity(device: device, inode: inode)
    }
}

final class UpdateDeferredRelaunchCommand {
    private let request: UpdateDeferredRelaunchRequest
    private let runningBundleURL: URL
    private let processChecker: any UpdateProcessIdentityChecking
    private let attempts: Int
    private let intervalMicroseconds: useconds_t
    private let open: (URL) -> Bool

    init(
        request: UpdateDeferredRelaunchRequest,
        runningBundleURL: URL = Bundle.main.bundleURL,
        processChecker: any UpdateProcessIdentityChecking =
            LiveUpdateProcessIdentityChecker(),
        attempts: Int = 200,
        intervalMicroseconds: useconds_t = 50_000,
        open: @escaping (URL) -> Bool = UpdateDeferredRelaunchCommand.openApp
    ) {
        self.request = request
        self.runningBundleURL = runningBundleURL.standardizedFileURL
        self.processChecker = processChecker
        self.attempts = attempts
        self.intervalMicroseconds = intervalMicroseconds
        self.open = open
    }

    func run() -> Int32 {
        guard runningBundleURL == request.appURL,
              identity(
                at: request.appURL,
                kind: mode_t(S_IFDIR)
              ) == request.expectedAppIdentity else {
            return 1
        }
        for _ in 0..<attempts {
            switch processChecker.status(for: request.parent.pid) {
            case .live(let identity) where identity == request.parent:
                usleep(intervalMicroseconds)
            case .unknown:
                usleep(intervalMicroseconds)
            case .live, .absent:
                guard identity(
                    at: request.appURL,
                    kind: mode_t(S_IFDIR)
                ) == request.expectedAppIdentity else {
                    return 1
                }
                return open(request.appURL) ? 0 : 1
            }
        }
        return 1
    }

    private func identity(
        at url: URL,
        kind: mode_t
    ) -> UpdateFilesystemIdentity? {
        var info = stat()
        guard url.path.withCString({ Darwin.lstat($0, &info) }) == 0,
              info.st_uid == getuid(),
              info.st_mode & mode_t(S_IFMT) == kind else {
            return nil
        }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }

    private static func openApp(_ appURL: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-n", appURL.path]
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}

private enum UpdateInstallIdentityDrift {
    static func allowsRemap(
        root: URL,
        actualRootIdentity: UpdateFilesystemIdentity,
        storedRootIdentity: UpdateFilesystemIdentity
    ) -> Bool {
        guard actualRootIdentity.inode == storedRootIdentity.inode,
              actualRootIdentity.device != storedRootIdentity.device else {
            return false
        }
        let markerURL = root.appendingPathComponent(".root-session.json")
        guard let markerData = try? UpdateInstallManifestPublisher.readProtocolFile(
            at: markerURL,
            maximumLength: 16_384
        ),
              let marker = try? JSONDecoder().decode(
                UpdateRootSessionMarker.self,
                from: markerData
              ),
              marker.schemaVersion == UpdateRootSessionMarker.currentSchemaVersion,
              marker.runtimeRootIdentity == storedRootIdentity else {
            return false
        }
        let descriptor = root.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { return false }
        defer { _ = Darwin.close(descriptor) }
        let provider = LiveUpdatePersistentFilesystemIdentityProvider()
        guard let currentBootSession = provider.bootSessionID(),
              currentBootSession != marker.bootSessionID,
              provider.identity(for: descriptor)
                == marker.persistentRootIdentity else {
            return false
        }
        return true
    }

    static func remap(
        _ identity: UpdateFilesystemIdentity,
        toDevice device: UInt64,
        when allowed: Bool
    ) -> UpdateFilesystemIdentity {
        guard allowed else { return identity }
        return UpdateFilesystemIdentity(device: device, inode: identity.inode)
    }
}

enum UpdateInterruptedInstallRecovery {
    private static func interruptedRecoveryBlocked(
        root: URL,
        line: Int = #line
    ) -> UpdateInterruptedInstallRecoveryResult {
        UpdateDiagnosticsLog.install(
            "interrupted install recovery blocked at UpdateInstaller.swift:\(line)",
            root: root
        )
        return .blocked
    }

    static func runBeforeAppStartup(
        root: URL = UpdateDirectories.defaultUpdatesDirectory(),
        currentAppURL: URL = Bundle.main.bundleURL,
        launchRecovery: (
            _ executableURL: URL,
            _ arguments: [String],
            _ token: UUID
        ) -> Int32 = launchRecoveryProcess,
        scheduleReopen: (
            _ request: UpdateDeferredRelaunchRequest
        ) -> Bool = scheduleReopenAfterCurrentProcessExit
    ) -> UpdateInterruptedInstallRecoveryResult {
        let canonicalRoot = root.standardizedFileURL
        let canonicalCurrent = currentAppURL.standardizedFileURL
        let lockRoot = canonicalRoot.appendingPathComponent(
            ".transaction-lock",
            isDirectory: true
        )
        let manifestURL = lockRoot.appendingPathComponent("manifest.json")
        guard let rootIdentity = identity(
            at: canonicalRoot,
            kind: mode_t(S_IFDIR)
        ),
        let lockIdentity = identity(
            at: lockRoot,
            kind: mode_t(S_IFDIR)
        ),
        identity(at: manifestURL, kind: mode_t(S_IFREG)) != nil,
        let data = try? UpdateInstallManifestPublisher.readProtocolFile(
            at: manifestURL,
            maximumLength: 1_048_576
        ),
        var manifest = try? JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: data
        ),
        manifest.phase == .installing else {
            return .continueStartup
        }
        guard let storedRootIdentity = manifest.installUpdatesRootIdentity,
              let storedLockIdentity = manifest.installCanonicalLockIdentity else {
            return interruptedRecoveryBlocked(root: canonicalRoot)
        }
        let allowsIdentityRemap = UpdateInstallIdentityDrift.allowsRemap(
            root: canonicalRoot,
            actualRootIdentity: rootIdentity,
            storedRootIdentity: storedRootIdentity
        )
        guard (storedRootIdentity == rootIdentity || allowsIdentityRemap),
              (
                storedLockIdentity == lockIdentity
                    || allowsIdentityRemap
                        && storedLockIdentity.inode == lockIdentity.inode
              ),
              manifest.downloadRoot.standardizedFileURL
                == canonicalRoot.appendingPathComponent(
                    manifest.transactionID.uuidString,
                    isDirectory: true
                ).standardizedFileURL,
              let token = manifest.installHandoffToken,
              let originalIdentity = manifest.installOriginalAppIdentity,
              let stagedIdentity = manifest.stagedAppIdentity,
              originalIdentity != stagedIdentity,
              exactProcessIsGone(manifest.owner) else {
            return interruptedRecoveryBlocked(root: canonicalRoot)
        }
        let effectiveOriginalIdentity = UpdateInstallIdentityDrift.remap(
            originalIdentity,
            toDevice: rootIdentity.device,
            when: allowsIdentityRemap
        )
        let effectiveStagedIdentity = UpdateInstallIdentityDrift.remap(
            stagedIdentity,
            toDevice: rootIdentity.device,
            when: allowsIdentityRemap
        )
        let stagedAppURL = manifest.stagingRoot.appendingPathComponent(
            "Nusto.app",
            isDirectory: true
        ).standardizedFileURL
        guard let currentIdentity = identity(
            at: canonicalCurrent,
            kind: mode_t(S_IFDIR)
        ) else {
            return interruptedRecoveryBlocked(root: canonicalRoot)
        }
        let retainedIdentity = identity(
            at: stagedAppURL,
            kind: mode_t(S_IFDIR)
        )

        if manifest.installHealthConfirmed {
            guard currentIdentity == effectiveStagedIdentity,
                  retainedIdentity == effectiveOriginalIdentity
                    || retainedIdentity == nil else {
                return interruptedRecoveryBlocked(root: canonicalRoot)
            }
            let original = manifest
            manifest = UpdateInstallManifestPublisher.terminalized(manifest)
            do {
                try UpdateInstallManifestPublisher.publish(
                    manifest,
                    replacing: original,
                    in: lockRoot,
                    expectedLockIdentity: lockIdentity
                )
                return .continueStartup
            } catch {
                return interruptedRecoveryBlocked(root: canonicalRoot)
            }
        }

        if currentIdentity == effectiveOriginalIdentity,
           retainedIdentity == effectiveStagedIdentity {
            let original = manifest
            manifest = UpdateInstallManifestPublisher.terminalized(manifest)
            do {
                try UpdateInstallManifestPublisher.publish(
                    manifest,
                    replacing: original,
                    in: lockRoot,
                    expectedLockIdentity: lockIdentity
                )
                return .continueStartup
            } catch {
                return interruptedRecoveryBlocked(root: canonicalRoot)
            }
        }

        // The current bundle is neither the original nor the staged one: the
        // user replaced the app out of band (e.g. a manual install). When the
        // running version reached the target, this transaction is superseded
        // — terminalize it so startup recovery can quarantine its leftovers
        // through the normal finished path. A lower running version is
        // ambiguous and stays blocked.
        if currentIdentity != effectiveOriginalIdentity,
           currentIdentity != effectiveStagedIdentity,
           let shortVersion = Bundle.main.infoDictionary?[
               "CFBundleShortVersionString"
           ] as? String,
           UpdateSemanticVersion(shortVersion)
               >= UpdateSemanticVersion(manifest.targetVersion) {
            let original = manifest
            manifest = UpdateInstallManifestPublisher.terminalized(manifest)
            do {
                try UpdateInstallManifestPublisher.publish(
                    manifest,
                    replacing: original,
                    in: lockRoot,
                    expectedLockIdentity: lockIdentity
                )
                UpdateDiagnosticsLog.install(
                    "interrupted install recovery: transaction superseded by app version \(shortVersion), terminalized",
                    root: canonicalRoot
                )
                return .continueStartup
            } catch {
                return interruptedRecoveryBlocked(root: canonicalRoot)
            }
        }

        guard currentIdentity == effectiveStagedIdentity,
              retainedIdentity == effectiveOriginalIdentity else {
            return interruptedRecoveryBlocked(root: canonicalRoot)
        }
        let recoveryExecutable = stagedAppURL.appendingPathComponent(
            "Contents/MacOS/Nusto"
        )
        UpdateDiagnosticsLog.install(
            "interrupted install recovery: running from staged bundle, rolling back via recovery swap",
            root: canonicalRoot
        )
        _ = launchRecovery(
            recoveryExecutable,
            [
                UpdateInstallAppSwapRequest.recoveryArgument,
                canonicalRoot.path,
                manifest.transactionID.uuidString,
                String(manifest.owner.pid),
                canonicalCurrent.path,
                stagedAppURL.path,
                "\(effectiveStagedIdentity.device):\(effectiveStagedIdentity.inode)",
                "\(effectiveOriginalIdentity.device):\(effectiveOriginalIdentity.inode)",
            ],
            token
        )
        let recoveredCurrentIdentity = identity(
            at: canonicalCurrent,
            kind: mode_t(S_IFDIR)
        )
        let recoveredStagedIdentity = identity(
            at: stagedAppURL,
            kind: mode_t(S_IFDIR)
        )
        guard recoveredCurrentIdentity == effectiveOriginalIdentity,
              recoveredStagedIdentity == effectiveStagedIdentity else {
            return interruptedRecoveryBlocked(root: canonicalRoot)
        }

        // The recovery executable can be killed or fail after the namespace
        // swap but before publishing the terminal manifest. The on-disk
        // identities are authoritative, not its exit status.
        terminalizeRecoveredManifestIfNeeded(
            at: manifestURL,
            in: lockRoot,
            expectedLockIdentity: lockIdentity,
            transactionID: manifest.transactionID,
            token: token
        )
        if let parentIdentity = UpdateProcessIdentity.current() {
            _ = scheduleReopen(UpdateDeferredRelaunchRequest(
                parent: parentIdentity,
                appURL: canonicalCurrent,
                expectedAppIdentity: effectiveOriginalIdentity
            ))
        }
        // This process is executing from the retained candidate bundle, which
        // has moved back under staging. It must exit even if the deferred
        // relaunch cannot be scheduled; the next manual launch will see the
        // exact rolled-back layout and complete recovery.
        UpdateDiagnosticsLog.install(
            "interrupted install recovery: rollback complete, exiting for deferred relaunch",
            root: canonicalRoot
        )
        return .exitAfterRelaunch
    }

    private static func terminalizeRecoveredManifestIfNeeded(
        at manifestURL: URL,
        in lockRoot: URL,
        expectedLockIdentity: UpdateFilesystemIdentity,
        transactionID: UUID,
        token: UUID
    ) {
        guard let data = try? UpdateInstallManifestPublisher.readProtocolFile(
            at: manifestURL,
            maximumLength: 1_048_576
        ),
        let current = try? JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: data
        ),
        current.transactionID == transactionID else {
            return
        }
        if current.phase == .finished {
            return
        }
        guard current.phase == .installing,
              current.installHandoffToken == token else {
            return
        }
        try? UpdateInstallManifestPublisher.publish(
            UpdateInstallManifestPublisher.terminalized(current),
            replacing: current,
            in: lockRoot,
            expectedLockIdentity: expectedLockIdentity
        )
    }

    private static func launchRecoveryProcess(
        executableURL: URL,
        arguments: [String],
        token: UUID
    ) -> Int32 {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        let input = Pipe()
        process.standardInput = input
        do {
            try process.run()
            input.fileHandleForWriting.write(Data(token.uuidString.utf8))
            try input.fileHandleForWriting.close()
            for _ in 0..<100 {
                if !process.isRunning {
                    return process.terminationStatus
                }
                usleep(50_000)
            }
            process.terminate()
            for _ in 0..<20 {
                if !process.isRunning {
                    return 1
                }
                usleep(50_000)
            }
            _ = Darwin.kill(process.processIdentifier, SIGKILL)
            return 1
        } catch {
            try? input.fileHandleForWriting.close()
            return 1
        }
    }

    private static func scheduleReopenAfterCurrentProcessExit(
        _ request: UpdateDeferredRelaunchRequest
    ) -> Bool {
        let process = Process()
        process.executableURL = request.appURL.appendingPathComponent(
            "Contents/MacOS/Nusto"
        )
        process.arguments = request.arguments
        do {
            try process.run()
            return true
        } catch {
            return false
        }
    }

    private static func identity(
        at url: URL,
        kind: mode_t
    ) -> UpdateFilesystemIdentity? {
        var info = stat()
        guard url.path.withCString({ Darwin.lstat($0, &info) }) == 0,
              info.st_uid == getuid(),
              info.st_mode & mode_t(S_IFMT) == kind else {
            return nil
        }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }

    private static func exactProcessIsGone(
        _ owner: UpdateProcessIdentity
    ) -> Bool {
        switch LiveUpdateProcessIdentityChecker().status(for: owner.pid) {
        case .absent:
            return true
        case .live(let identity):
            return identity != owner
        case .unknown:
            return false
        }
    }
}

struct UpdateLockRetirementRequest: Equatable, Sendable {
    let root: URL
    let transactionID: UUID
    let token: UUID
    let helperPID: Int32
}

final class UpdateLockRetirementCommand {
    typealias Operation = @Sendable (UpdateLockRetirementRequest) async throws -> Void

    private let request: UpdateLockRetirementRequest
    private let operation: Operation

    init(
        request: UpdateLockRetirementRequest,
        operation: @escaping Operation = { request in
            try await UpdateLockRetirementCommand.perform(request)
        }
    ) {
        self.request = request
        self.operation = operation
    }

    func run() -> Int32 {
        let semaphore = DispatchSemaphore(value: 0)
        let result = LockRetirementCommandResult()
        let request = request
        let operation = operation
        Task.detached {
            do {
                try await operation(request)
                result.store(0)
            } catch {
                UpdateDiagnosticsLog.install(
                    "retire-update-lock failed: \(error.localizedDescription)",
                    root: request.root
                )
                result.store(1)
            }
            semaphore.signal()
        }
        semaphore.wait()
        return result.value
    }

#if D5_EVIDENCE_HARNESS
    static func runEvidenceDescriptorBound(
        rootDescriptor: Int32,
        displayRoot: URL,
        transactionID: UUID,
        token: UUID,
        helperPID: Int32,
        timeout: DispatchTimeInterval = .seconds(10),
        schedule: @escaping (@escaping @Sendable () async -> Void) -> Void = { operation in
            Task.detached(priority: .userInitiated) { await operation() }
        }
    ) -> Int32 {
        let semaphore = DispatchSemaphore(value: 0)
        let result = LockRetirementCommandResult()
        schedule {
            do {
                guard let identity = UpdateProcessIdentity.current() else {
                    throw UpdateTransactionCoordinatorError.staleLease
                }
                let coordinator = try UpdateTransactionCoordinator(
                    evidenceRootDescriptor: rootDescriptor,
                    displayRoot: displayRoot,
                    ownerIdentity: identity,
                    identityChecker: LockRetirementProcessIdentityChecker()
                )
                _ = try await coordinator.retireInstallingLock(
                    transactionID: transactionID,
                    token: token,
                    helperPID: helperPID
                )
                result.store(0)
            } catch {
                result.store(1)
            }
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + timeout) == .success else { return 1 }
        return result.value
    }
#endif

    private static func perform(_ request: UpdateLockRetirementRequest) async throws {
        guard let identity = UpdateProcessIdentity.current() else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        let coordinator = try UpdateTransactionCoordinator(
            root: request.root,
            ownerIdentity: identity,
            identityChecker: LockRetirementProcessIdentityChecker()
        )
        _ = try await coordinator.retireInstallingLock(
            transactionID: request.transactionID,
            token: request.token,
            helperPID: request.helperPID
        )
    }
}

private final class LockRetirementCommandResult: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Int32 = 1

    var value: Int32 { lock.withLock { storedValue } }

    func store(_ value: Int32) {
        lock.withLock { storedValue = value }
    }
}

private struct LockRetirementProcessIdentityChecker: UpdateProcessIdentityChecking {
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

enum UpdateInstallerError: LocalizedError, Equatable {
    case missingCurrentAppURL
    case missingStagedApp(URL)
    case scriptLaunchFailed(String)
    case installStateUncertain(String)
    case swapFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingCurrentAppURL:
            "Current app URL is not available."
        case .missingStagedApp(let url):
            "Staged update app is not available at \(url.path)."
        case .scriptLaunchFailed(let message):
            "Update installer helper could not be launched: \(message)"
        case .installStateUncertain(let message):
            "Update installer state could not be safely retried: \(message)"
        case .swapFailed(let message):
            "Update app swap failed: \(message)"
        }
    }
}

struct InstallScriptParentIdentityAssertions: Sendable {
    let currentRootURL: URL
    let currentRootIdentity: UpdateFilesystemIdentity
    let currentParentURL: URL
    let currentParentIdentity: UpdateFilesystemIdentity
    let updatesRootURL: URL
    let updatesRootIdentity: UpdateFilesystemIdentity
    let stagingParentURL: URL
    let stagingParentIdentity: UpdateFilesystemIdentity
}

#if D5_EVIDENCE_HARNESS
struct D5UpdateInstallerDescriptorSet: Sendable {
    static let currentFD: Int32 = 200
    static let updatesFD: Int32 = 201
    static let transactionFD: Int32 = 202
    static let stagingFD: Int32 = 203

    let current: Int32
    let updates: Int32
    let transaction: Int32
    let staging: Int32

    static let inherited = D5UpdateInstallerDescriptorSet(
        current: currentFD,
        updates: updatesFD,
        transaction: transactionFD,
        staging: stagingFD
    )
}

enum D5UpdateInstallerDescriptorCommandEvent: Equatable, Sendable {
    case beforeNamespaceMutation
    case beforeAtomicCapture
}

struct InstallScriptDescriptorOperations: Sendable {
    static let helperBrokerFD: Int32 = 196
}

final class D5UpdateInstallerDescriptorCommand {
    typealias Observer = (D5UpdateInstallerDescriptorCommandEvent) throws -> Void

    private let descriptors: D5UpdateInstallerDescriptorSet
    private let observe: Observer

    init(
        descriptors: D5UpdateInstallerDescriptorSet = .inherited,
        observe: @escaping Observer = { _ in }
    ) {
        self.descriptors = descriptors
        self.observe = observe
    }

    func run(arguments: [String]) -> Int32 {
        do {
            try execute(arguments)
            return 0
        } catch {
            return 1
        }
    }

    private func execute(_ arguments: [String]) throws {
        guard let operation = arguments.first else { throw D5DescriptorCommandError.invalidArguments }
        switch (operation, arguments.count) {
        case ("current-to-backup", 3):
            try moveDirectory(
                fromParent: descriptors.current,
                from: "Nusto.app",
                toParent: descriptors.current,
                to: try backupName(arguments[1]),
                expected: try identity(arguments[2])
            )
        case ("staged-to-current", 2):
            try moveDirectory(
                fromParent: descriptors.staging,
                from: "Nusto.app",
                toParent: descriptors.current,
                to: "Nusto.app",
                expected: try identity(arguments[1])
            )
        case ("current-to-staged", 2):
            try moveDirectory(
                fromParent: descriptors.current,
                from: "Nusto.app",
                toParent: descriptors.staging,
                to: "Nusto.app",
                expected: try identity(arguments[1])
            )
        case ("backup-to-current", 3):
            try moveDirectory(
                fromParent: descriptors.current,
                from: try backupName(arguments[1]),
                toParent: descriptors.current,
                to: "Nusto.app",
                expected: try identity(arguments[2])
            )
        case ("remove-backup", 3):
            try removeTree(
                parent: descriptors.current,
                name: try backupName(arguments[1]),
                expected: try identity(arguments[2])
            )
        case ("remove-archive", 2):
            try unlinkRegular(
                parent: descriptors.transaction,
                name: "update.zip",
                expected: try identity(arguments[1])
            )
        case ("remove-staging", 2):
            try removeEmptyDirectory(
                parent: descriptors.transaction,
                name: "Staging",
                retained: descriptors.staging,
                expected: try identity(arguments[1])
            )
        case ("remove-script", 2):
            try unlinkRegular(
                parent: descriptors.transaction,
                name: "install.zsh",
                expected: try identity(arguments[1])
            )
        case ("remove-transaction", 3):
            let transactionID = arguments[1]
            guard UUID(uuidString: transactionID)?.uuidString == transactionID else {
                throw D5DescriptorCommandError.invalidArguments
            }
            try removeEmptyDirectory(
                parent: descriptors.updates,
                name: transactionID,
                retained: descriptors.transaction,
                expected: try identity(arguments[2])
            )
        default:
            throw D5DescriptorCommandError.invalidArguments
        }
    }

    private func moveDirectory(
        fromParent: Int32,
        from: String,
        toParent: Int32,
        to: String,
        expected: UpdateFilesystemIdentity
    ) throws {
        let source = try openDirectory(parent: fromParent, name: from, expected: expected)
        defer { close(source) }
        let sourceParent = try metadata(fromParent, kind: mode_t(S_IFDIR))
        let destinationParent = fromParent == toParent
            ? sourceParent
            : try metadata(toParent, kind: mode_t(S_IFDIR))
        try requireAbsent(parent: toParent, name: to)
        try observe(.beforeNamespaceMutation)
        try requireStable(sourceParent, descriptor: fromParent)
        if fromParent != toParent { try requireStable(destinationParent, descriptor: toParent) }
        try requireIdentity(parent: fromParent, name: from, expected: expected, retained: source)
        try requireAbsent(parent: toParent, name: to)
        guard from.withCString({ sourceName in
            to.withCString { destinationName in
                renameatx_np(
                    fromParent,
                    sourceName,
                    toParent,
                    destinationName,
                    UInt32(RENAME_EXCL)
                )
            }
        }) == 0 else { throw D5DescriptorCommandError.posix(errno) }
        try requireIdentity(parent: toParent, name: to, expected: expected, retained: source)
        try requireAbsent(parent: fromParent, name: from)
        guard fsync(fromParent) == 0,
              fromParent == toParent || fsync(toParent) == 0 else {
            throw D5DescriptorCommandError.posix(errno)
        }
    }

    private func removeTree(parent: Int32, name: String, expected: UpdateFilesystemIdentity) throws {
        let source = try openDirectory(parent: parent, name: name, expected: expected)
        defer { close(source) }
        let sourceMetadata = try metadata(source, kind: mode_t(S_IFDIR))
        let parentMetadata = try metadata(parent, kind: mode_t(S_IFDIR))
        try observe(.beforeNamespaceMutation)
        try requireStable(parentMetadata, descriptor: parent)
        try requireIdentity(parent: parent, name: name, expected: expected, retained: source)
        let quarantine = try captureForRemoval(
            parent: parent,
            name: name,
            expected: expected,
            retained: source,
            metadata: sourceMetadata
        )
        try removeContents(source, depth: 0)
        try requireIdentity(parent: parent, name: quarantine, expected: expected, retained: source)
        guard quarantine.withCString({ unlinkat(parent, $0, AT_REMOVEDIR) }) == 0,
              fsync(parent) == 0 else {
            throw D5DescriptorCommandError.posix(errno)
        }
    }

    private func removeContents(_ directory: Int32, depth: Int) throws {
        guard depth <= 64 else { throw D5DescriptorCommandError.invalidAuthority }
        for name in try childNames(directory) {
            var info = stat()
            guard name.withCString({ fstatat(directory, $0, &info, AT_SYMLINK_NOFOLLOW) }) == 0,
                  info.st_uid == getuid() else {
                throw D5DescriptorCommandError.invalidAuthority
            }
            let kind = info.st_mode & mode_t(S_IFMT)
            if kind == mode_t(S_IFDIR) {
                let child = try openDirectory(
                    parent: directory,
                    name: name,
                    expected: filesystemIdentity(info)
                )
                do {
                    defer { close(child) }
                    try removeContents(child, depth: depth + 1)
                    try observe(.beforeNamespaceMutation)
                    try requireIdentity(
                        parent: directory,
                        name: name,
                        expected: filesystemIdentity(info),
                        retained: child
                    )
                    guard name.withCString({ unlinkat(directory, $0, AT_REMOVEDIR) }) == 0 else {
                        throw D5DescriptorCommandError.posix(errno)
                    }
                }
            } else {
                guard kind == mode_t(S_IFREG) || kind == mode_t(S_IFLNK) else {
                    throw D5DescriptorCommandError.invalidAuthority
                }
                let expected = filesystemIdentity(info)
                let child = kind == mode_t(S_IFREG)
                    ? try openRegular(parent: directory, name: name, expected: expected)
                    : try openSymbolicLink(parent: directory, name: name, expected: expected)
                do {
                    defer { close(child) }
                    try observe(.beforeNamespaceMutation)
                    try requireIdentity(
                        parent: directory,
                        name: name,
                        expected: expected,
                        retained: child
                    )
                    guard name.withCString({ unlinkat(directory, $0, 0) }) == 0 else {
                        throw D5DescriptorCommandError.posix(errno)
                    }
                }
            }
        }
        guard try childNames(directory).isEmpty, fsync(directory) == 0 else {
            throw D5DescriptorCommandError.invalidAuthority
        }
    }

    private func unlinkRegular(parent: Int32, name: String, expected: UpdateFilesystemIdentity) throws {
        let source = try openRegular(parent: parent, name: name, expected: expected)
        defer { close(source) }
        let sourceMetadata = try metadata(source, kind: mode_t(S_IFREG))
        let parentMetadata = try metadata(parent, kind: mode_t(S_IFDIR))
        try observe(.beforeNamespaceMutation)
        try requireStable(parentMetadata, descriptor: parent)
        try requireIdentity(parent: parent, name: name, expected: expected, retained: source)
        let quarantine = try captureForRemoval(
            parent: parent,
            name: name,
            expected: expected,
            retained: source,
            metadata: sourceMetadata
        )
        guard quarantine.withCString({ unlinkat(parent, $0, 0) }) == 0,
              fsync(parent) == 0 else {
            throw D5DescriptorCommandError.posix(errno)
        }
    }

    private func removeEmptyDirectory(
        parent: Int32,
        name: String,
        retained: Int32,
        expected: UpdateFilesystemIdentity
    ) throws {
        let parentMetadata = try metadata(parent, kind: mode_t(S_IFDIR))
        let retainedMetadata = try metadata(retained, kind: mode_t(S_IFDIR))
        guard filesystemIdentity(retainedMetadata) == expected,
              try childNames(retained).isEmpty else {
            throw D5DescriptorCommandError.invalidAuthority
        }
        try observe(.beforeNamespaceMutation)
        try requireStable(parentMetadata, descriptor: parent)
        try requireIdentity(parent: parent, name: name, expected: expected, retained: retained)
        let quarantine = try captureForRemoval(
            parent: parent,
            name: name,
            expected: expected,
            retained: retained,
            metadata: retainedMetadata
        )
        guard quarantine.withCString({ unlinkat(parent, $0, AT_REMOVEDIR) }) == 0,
              fsync(parent) == 0 else {
            throw D5DescriptorCommandError.posix(errno)
        }
    }

    private func captureForRemoval(
        parent: Int32,
        name: String,
        expected: UpdateFilesystemIdentity,
        retained: Int32,
        metadata expectedMetadata: stat
    ) throws -> String {
        let quarantine = ".nusto-update-quarantine-d\(expected.device)-i\(expected.inode)-\(UUID().uuidString)"
        guard validName(quarantine) else { throw D5DescriptorCommandError.invalidAuthority }
        try requireAbsent(parent: parent, name: quarantine)
        try observe(.beforeAtomicCapture)
        guard name.withCString({ sourceName in
            quarantine.withCString { quarantineName in
                renameatx_np(
                    parent,
                    sourceName,
                    parent,
                    quarantineName,
                    UInt32(RENAME_EXCL)
                )
            }
        }) == 0,
        fsync(parent) == 0 else {
            throw D5DescriptorCommandError.posix(errno)
        }
        try requireIdentity(
            parent: parent,
            name: quarantine,
            expected: expected,
            retained: retained
        )
        let capturedMetadata = try metadata(retained)
        guard stableCapture(expectedMetadata, capturedMetadata) else {
            throw D5DescriptorCommandError.invalidAuthority
        }
        return quarantine
    }

    private func openDirectory(
        parent: Int32,
        name: String,
        expected: UpdateFilesystemIdentity
    ) throws -> Int32 {
        guard validName(name) else { throw D5DescriptorCommandError.invalidArguments }
        let descriptor = name.withCString {
            openat(parent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw D5DescriptorCommandError.posix(errno) }
        do {
            let info = try metadata(descriptor, kind: mode_t(S_IFDIR))
            guard filesystemIdentity(info) == expected else {
                throw D5DescriptorCommandError.invalidAuthority
            }
            try requireIdentity(parent: parent, name: name, expected: expected, retained: descriptor)
            return descriptor
        } catch {
            close(descriptor)
            throw error
        }
    }

    private func openRegular(
        parent: Int32,
        name: String,
        expected: UpdateFilesystemIdentity
    ) throws -> Int32 {
        guard validName(name) else { throw D5DescriptorCommandError.invalidArguments }
        let descriptor = name.withCString {
            openat(parent, $0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw D5DescriptorCommandError.posix(errno) }
        do {
            let info = try metadata(descriptor, kind: mode_t(S_IFREG))
            guard filesystemIdentity(info) == expected else {
                throw D5DescriptorCommandError.invalidAuthority
            }
            try requireIdentity(parent: parent, name: name, expected: expected, retained: descriptor)
            return descriptor
        } catch {
            close(descriptor)
            throw error
        }
    }

    private func openSymbolicLink(
        parent: Int32,
        name: String,
        expected: UpdateFilesystemIdentity
    ) throws -> Int32 {
        guard validName(name) else { throw D5DescriptorCommandError.invalidArguments }
        let descriptor = name.withCString {
            openat(parent, $0, O_RDONLY | O_NONBLOCK | O_SYMLINK | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw D5DescriptorCommandError.posix(errno) }
        do {
            let info = try metadata(descriptor, kind: mode_t(S_IFLNK))
            guard filesystemIdentity(info) == expected else {
                throw D5DescriptorCommandError.invalidAuthority
            }
            try requireIdentity(parent: parent, name: name, expected: expected, retained: descriptor)
            return descriptor
        } catch {
            close(descriptor)
            throw error
        }
    }

    private func requireIdentity(
        parent: Int32,
        name: String,
        expected: UpdateFilesystemIdentity,
        retained: Int32
    ) throws {
        var pathInfo = stat()
        let retainedInfo = try metadata(retained)
        guard name.withCString({ fstatat(parent, $0, &pathInfo, AT_SYMLINK_NOFOLLOW) }) == 0,
              filesystemIdentity(pathInfo) == expected,
              filesystemIdentity(retainedInfo) == expected,
              pathInfo.st_gen == retainedInfo.st_gen,
              pathInfo.st_mode == retainedInfo.st_mode,
              pathInfo.st_uid == getuid() else {
            throw D5DescriptorCommandError.invalidAuthority
        }
    }

    private func requireAbsent(parent: Int32, name: String) throws {
        guard validName(name) else { throw D5DescriptorCommandError.invalidArguments }
        var info = stat()
        let result = name.withCString { fstatat(parent, $0, &info, AT_SYMLINK_NOFOLLOW) }
        guard result != 0, errno == ENOENT else {
            throw D5DescriptorCommandError.invalidAuthority
        }
    }

    private func requireStable(_ expected: stat, descriptor: Int32) throws {
        let current = try metadata(descriptor)
        guard stable(expected, current) else { throw D5DescriptorCommandError.invalidAuthority }
    }

    private func metadata(_ descriptor: Int32, kind: mode_t? = nil) throws -> stat {
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              info.st_uid == getuid(),
              kind == nil || info.st_mode & mode_t(S_IFMT) == kind else {
            throw D5DescriptorCommandError.invalidAuthority
        }
        return info
    }

    private func identity(_ value: String) throws -> UpdateFilesystemIdentity {
        let fields = value.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 2,
              let device = UInt64(fields[0]), device != 0,
              let inode = UInt64(fields[1]), inode != 0 else {
            throw D5DescriptorCommandError.invalidArguments
        }
        return UpdateFilesystemIdentity(device: device, inode: inode)
    }

    private func backupName(_ value: String) throws -> String {
        guard value.hasPrefix("Nusto.app.backup-"), value.count <= 255,
              validName(value),
              value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0)) }) else {
            throw D5DescriptorCommandError.invalidArguments
        }
        return value
    }

    private func childNames(_ descriptor: Int32) throws -> [String] {
        let duplicate = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard duplicate >= 0 else { throw D5DescriptorCommandError.posix(errno) }
        guard let directory = fdopendir(duplicate) else {
            let code = errno
            close(duplicate)
            throw D5DescriptorCommandError.posix(code)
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
            if name == "." || name == ".." { continue }
            guard validName(name), names.count < 100_000 else {
                throw D5DescriptorCommandError.invalidAuthority
            }
            names.append(name)
            errno = 0
        }
        guard errno == 0 else { throw D5DescriptorCommandError.posix(errno) }
        return names.sorted()
    }

    private func stable(_ lhs: stat, _ rhs: stat) -> Bool {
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

    private func stableCapture(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev
            && lhs.st_ino == rhs.st_ino
            && lhs.st_gen == rhs.st_gen
            && lhs.st_mode == rhs.st_mode
            && lhs.st_uid == rhs.st_uid
            && lhs.st_size == rhs.st_size
            && lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec
            && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec
    }

    private func filesystemIdentity(_ info: stat) -> UpdateFilesystemIdentity {
        UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }

    private func validName(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".."
            && !value.contains("/") && !value.contains("\0")
    }
}

enum D5UpdateBrokerWire {
    static let inheritedBrokerFD: Int32 = 197
    private static let authorityMarker: UInt8 = 0xD5
    private static let maximumLineBytes = 4_096

    static func socketPair() throws -> (parent: Int32, child: Int32) {
        var values: [Int32] = [-1, -1]
        guard Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &values) == 0 else {
            throw D5DescriptorCommandError.posix(errno)
        }
        return try normalizeSocketPair((values[0], values[1]))
    }

    static func normalizeSocketPair(
        _ values: (parent: Int32, child: Int32),
        duplicate: (Int32) -> Int32 = { fcntl($0, F_DUPFD_CLOEXEC, 204) }
    ) throws -> (parent: Int32, child: Int32) {
        defer {
            close(values.child)
            close(values.parent)
        }
        let parent = duplicate(values.parent)
        guard parent >= 204 else {
            if parent >= 0 { close(parent) }
            throw D5DescriptorCommandError.posix(errno)
        }
        let child = duplicate(values.child)
        guard child >= 204, child != parent else {
            if child >= 0 { close(child) }
            close(parent)
            throw D5DescriptorCommandError.posix(errno)
        }
        return (parent, child)
    }

    static func sendAuthority(_ descriptors: D5UpdateInstallerDescriptorSet, to socket: Int32) throws {
        let values = [
            descriptors.current,
            descriptors.updates,
            descriptors.transaction,
            descriptors.staging,
        ]
        let headerBytes = aligned(MemoryLayout<cmsghdr>.size)
        let payloadBytes = values.count * MemoryLayout<Int32>.size
        var control = [UInt8](repeating: 0, count: headerBytes + aligned(payloadBytes))
        var marker = authorityMarker
        let sent = values.withUnsafeBytes { descriptorBytes in
            control.withUnsafeMutableBytes { controlBytes in
                let header = controlBytes.baseAddress!.assumingMemoryBound(to: cmsghdr.self)
                header.pointee.cmsg_len = UInt32(headerBytes + payloadBytes)
                header.pointee.cmsg_level = SOL_SOCKET
                header.pointee.cmsg_type = SCM_RIGHTS
                controlBytes.baseAddress!.advanced(by: headerBytes).copyMemory(
                    from: descriptorBytes.baseAddress!,
                    byteCount: payloadBytes
                )
                return withUnsafeMutablePointer(to: &marker) { markerPointer in
                    var vector = iovec(iov_base: markerPointer, iov_len: 1)
                    return withUnsafeMutablePointer(to: &vector) { vectorPointer in
                        var message = msghdr()
                        message.msg_iov = vectorPointer
                        message.msg_iovlen = 1
                        message.msg_control = controlBytes.baseAddress
                        message.msg_controllen = UInt32(controlBytes.count)
                        return Darwin.sendmsg(socket, &message, MSG_NOSIGNAL)
                    }
                }
            }
        }
        guard sent == 1 else { throw D5DescriptorCommandError.posix(errno) }
    }

    static func receiveAuthority(from socket: Int32) throws -> D5UpdateInstallerDescriptorSet {
        let descriptorCount = 4
        let headerBytes = aligned(MemoryLayout<cmsghdr>.size)
        let payloadBytes = descriptorCount * MemoryLayout<Int32>.size
        var control = [UInt8](repeating: 0, count: headerBytes + aligned(payloadBytes))
        var marker: UInt8 = 0
        let received = control.withUnsafeMutableBytes { controlBytes in
            withUnsafeMutablePointer(to: &marker) { markerPointer in
                var vector = iovec(iov_base: markerPointer, iov_len: 1)
                return withUnsafeMutablePointer(to: &vector) { vectorPointer in
                    var message = msghdr()
                    message.msg_iov = vectorPointer
                    message.msg_iovlen = 1
                    message.msg_control = controlBytes.baseAddress
                    message.msg_controllen = UInt32(controlBytes.count)
                    let count = Darwin.recvmsg(socket, &message, 0)
                    guard count == 1,
                          message.msg_flags & MSG_CTRUNC == 0,
                          message.msg_controllen >= UInt32(headerBytes + payloadBytes) else {
                        return count
                    }
                    let header = controlBytes.baseAddress!.assumingMemoryBound(to: cmsghdr.self).pointee
                    guard header.cmsg_level == SOL_SOCKET,
                          header.cmsg_type == SCM_RIGHTS,
                          header.cmsg_len == UInt32(headerBytes + payloadBytes) else {
                        return -1
                    }
                    return count
                }
            }
        }
        guard received == 1, marker == authorityMarker else {
            throw D5DescriptorCommandError.invalidAuthority
        }
        let values: [Int32] = control.withUnsafeBytes { bytes in
            (0..<descriptorCount).map {
                bytes.load(fromByteOffset: headerBytes + $0 * MemoryLayout<Int32>.size, as: Int32.self)
            }
        }
        guard Set(values).count == descriptorCount, values.allSatisfy({ $0 >= 0 }) else {
            values.filter { $0 >= 0 }.forEach { close($0) }
            throw D5DescriptorCommandError.invalidAuthority
        }
        return D5UpdateInstallerDescriptorSet(
            current: values[0],
            updates: values[1],
            transaction: values[2],
            staging: values[3]
        )
    }

    static func writeLine(_ value: String, to socket: Int32) throws {
        guard !value.contains("\n"), value.utf8.count <= maximumLineBytes else {
            throw D5DescriptorCommandError.invalidArguments
        }
        let data = Data((value + "\n").utf8)
        var offset = 0
        while offset < data.count {
            let count = data.withUnsafeBytes { bytes in
                Darwin.send(
                    socket,
                    bytes.baseAddress!.advanced(by: offset),
                    data.count - offset,
                    MSG_NOSIGNAL
                )
            }
            if count > 0 { offset += count; continue }
            if count < 0, errno == EINTR { continue }
            throw D5DescriptorCommandError.posix(errno)
        }
    }

    static func readLine(from socket: Int32) throws -> String {
        var data = Data()
        while data.count <= maximumLineBytes {
            var byte: UInt8 = 0
            let count = Darwin.recv(socket, &byte, 1, 0)
            if count == 1 {
                if byte == 0x0A {
                    guard let value = String(data: data, encoding: .utf8) else {
                        throw D5DescriptorCommandError.invalidArguments
                    }
                    return value
                }
                guard byte != 0 else { throw D5DescriptorCommandError.invalidArguments }
                data.append(byte)
                continue
            }
            if count < 0, errno == EINTR { continue }
            throw D5DescriptorCommandError.posix(count == 0 ? ECONNRESET : errno)
        }
        throw D5DescriptorCommandError.invalidArguments
    }

    private static func aligned(_ value: Int) -> Int { (value + 3) & ~3 }
}

private final class D5UpdateBrokerAuthority {
    let descriptors: D5UpdateInstallerDescriptorSet

    init(_ descriptors: D5UpdateInstallerDescriptorSet) throws {
        self.descriptors = descriptors
        for descriptor in [
            descriptors.current,
            descriptors.updates,
            descriptors.transaction,
            descriptors.staging,
        ] {
            var metadata = stat()
            guard fstat(descriptor, &metadata) == 0,
                  metadata.st_uid == getuid(),
                  metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else {
                throw D5DescriptorCommandError.invalidAuthority
            }
        }
    }

    deinit {
        close(descriptors.staging)
        close(descriptors.transaction)
        close(descriptors.updates)
        close(descriptors.current)
    }

    func runDescriptorRequest(helperPID: Int32, arguments: [String]) -> Int32 {
        guard let operationName = arguments.first else { return 1 }
        return withValidatedGate(helperPID: helperPID, operationName: operationName) {
            D5UpdateInstallerDescriptorCommand(descriptors: descriptors).run(arguments: arguments)
        } ?? 1
    }

    func retire(helperPID: Int32, transactionID: UUID, token: UUID) -> Int32 {
        guard withValidatedGate(helperPID: helperPID, operationName: "retire", operation: { 0 }) == 0,
              let root = Self.descriptorPath(descriptors.updates) else {
            return 1
        }
        return UpdateLockRetirementCommand.runEvidenceDescriptorBound(
            rootDescriptor: descriptors.updates,
            displayRoot: root,
            transactionID: transactionID,
            token: token,
            helperPID: helperPID
        )
    }

    private func withValidatedGate(
        helperPID: Int32,
        operationName: String,
        operation: () -> Int32
    ) -> Int32? {
        let gate = ".transaction-gate".withCString {
            openat(descriptors.updates, $0, O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        }
        guard gate >= 0 else { return nil }
        defer { close(gate) }
        var gateDescriptorInfo = stat()
        var gatePathInfo = stat()
        guard fstat(gate, &gateDescriptorInfo) == 0,
              ".transaction-gate".withCString({
                  fstatat(descriptors.updates, $0, &gatePathInfo, AT_SYMLINK_NOFOLLOW)
              }) == 0,
              sameOwned(gateDescriptorInfo, gatePathInfo, kind: mode_t(S_IFREG)),
              flock(gate, LOCK_EX | LOCK_NB) == 0 else { return nil }
        defer { _ = flock(gate, LOCK_UN) }
        guard ".transaction-gate".withCString({
            fstatat(descriptors.updates, $0, &gatePathInfo, AT_SYMLINK_NOFOLLOW)
        }) == 0,
        sameOwned(gateDescriptorInfo, gatePathInfo, kind: mode_t(S_IFREG)),
        let manifest = loadInstallingManifest(),
        manifest.owner.pid == helperPID,
        UpdateProcessIdentity.lookup(pid: helperPID) == manifest.owner,
        manifest.gateIdentity == UpdateGateIdentity(
            device: UInt64(bitPattern: Int64(gateDescriptorInfo.st_dev)),
            inode: UInt64(gateDescriptorInfo.st_ino)
        ),
        manifest.installUpdatesRootIdentity == identity(descriptors.updates),
        manifest.transactionRootIdentity == identity(descriptors.transaction),
        manifest.stagingRootIdentity == identity(descriptors.staging)
        else { return nil }
        let transactionCurrent = currentEntry(
            parent: descriptors.updates,
            name: manifest.transactionID.uuidString,
            retained: descriptors.transaction
        )
        let transactionAbsent = absent(
            parent: descriptors.updates,
            name: manifest.transactionID.uuidString
        )
        let stagingCurrent = currentEntry(
            parent: descriptors.transaction,
            name: "Staging",
            retained: descriptors.staging
        )
        let stagingAbsent = absent(parent: descriptors.transaction, name: "Staging")
        switch operationName {
        case "remove-script", "remove-transaction":
            guard transactionCurrent, stagingAbsent else { return nil }
        case "retire":
            guard transactionAbsent, stagingAbsent else { return nil }
        default:
            guard transactionCurrent, stagingCurrent else { return nil }
        }
        return operation()
    }

    private func loadInstallingManifest() -> UpdateTransactionManifest? {
        let lock = ".transaction-lock".withCString {
            openat(descriptors.updates, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard lock >= 0 else { return nil }
        defer { close(lock) }
        guard let lockIdentity = identity(lock) else { return nil }
        let file = "manifest.json".withCString {
            openat(lock, $0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        }
        guard file >= 0 else { return nil }
        defer { close(file) }
        var metadata = stat()
        guard fstat(file, &metadata) == 0,
              metadata.st_uid == getuid(),
              metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              metadata.st_size > 0,
              metadata.st_size <= 1_048_576 else { return nil }
        var data = Data(count: Int(metadata.st_size))
        let dataCount = data.count
        var offset = 0
        while offset < dataCount {
            let remaining = dataCount - offset
            let count = data.withUnsafeMutableBytes { bytes in
                pread(file, bytes.baseAddress!.advanced(by: offset), remaining, off_t(offset))
            }
            if count > 0 { offset += count; continue }
            if count < 0, errno == EINTR { continue }
            return nil
        }
        var extra: UInt8 = 0
        guard pread(file, &extra, 1, off_t(dataCount)) == 0,
              let manifest = try? JSONDecoder().decode(UpdateTransactionManifest.self, from: data),
              manifest.phase == .installing,
              manifest.installCanonicalLockIdentity == lockIdentity else { return nil }
        return manifest
    }

    private func currentEntry(parent: Int32, name: String, retained: Int32) -> Bool {
        var path = stat()
        var bound = stat()
        return name.withCString({ fstatat(parent, $0, &path, AT_SYMLINK_NOFOLLOW) }) == 0
            && fstat(retained, &bound) == 0
            && sameOwned(path, bound, kind: mode_t(S_IFDIR))
    }

    private func absent(parent: Int32, name: String) -> Bool {
        var metadata = stat()
        let result = name.withCString {
            fstatat(parent, $0, &metadata, AT_SYMLINK_NOFOLLOW)
        }
        return result != 0 && errno == ENOENT
    }

    private func identity(_ descriptor: Int32) -> UpdateFilesystemIdentity? {
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              metadata.st_uid == getuid(),
              metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { return nil }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(metadata.st_dev)),
            inode: UInt64(metadata.st_ino)
        )
    }

    private func sameOwned(_ lhs: stat, _ rhs: stat, kind: mode_t) -> Bool {
        lhs.st_dev == rhs.st_dev
            && lhs.st_ino == rhs.st_ino
            && lhs.st_gen == rhs.st_gen
            && lhs.st_uid == getuid()
            && rhs.st_uid == getuid()
            && lhs.st_mode & mode_t(S_IFMT) == kind
            && rhs.st_mode & mode_t(S_IFMT) == kind
    }

    private static func descriptorPath(_ descriptor: Int32) -> URL? {
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              info.st_uid == getuid(),
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else {
            return nil
        }
        var bytes = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard fcntl(descriptor, F_GETPATH, &bytes) == 0 else { return nil }
        let path = String(cString: bytes)
        guard path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }
}

enum D5UpdateBrokerMainCommand {
    static func run(arguments: [String]) -> Int32? {
        guard arguments.dropFirst().first == "--internal-d5-update-broker" else { return nil }
        guard arguments.count == 3,
              let nonce = UUID(uuidString: arguments[2]),
              nonce.uuidString == arguments[2],
              let identity = UpdateProcessIdentity.current() else { return 64 }
        let socket = D5UpdateBrokerWire.inheritedBrokerFD
        do {
            try D5UpdateBrokerWire.writeLine(
                "hello \(nonce.uuidString) \(identity.pid) \(identity.startSeconds) \(identity.startMicroseconds)",
                to: socket
            )
            let authority = try D5UpdateBrokerAuthority(
                D5UpdateBrokerWire.receiveAuthority(from: socket)
            )
            while true {
                let line = try D5UpdateBrokerWire.readLine(from: socket)
                if line == "shutdown" {
                    try D5UpdateBrokerWire.writeLine("ok", to: socket)
                    return 0
                }
                let fields = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
                guard fields.count >= 2,
                      fields.allSatisfy({ !$0.isEmpty }),
                      let helperPID = Int32(fields[0]), helperPID > 0 else {
                    try D5UpdateBrokerWire.writeLine("error", to: socket)
                    continue
                }
                let status: Int32
                if fields[1] == "retire" {
                    guard fields.count == 5,
                          let transactionID = UUID(uuidString: fields[2]),
                          transactionID.uuidString == fields[2],
                          let token = UUID(uuidString: fields[3]), token.uuidString == fields[3],
                          Int32(fields[4]) == helperPID else {
                        try D5UpdateBrokerWire.writeLine("error", to: socket)
                        continue
                    }
                    status = authority.retire(
                        helperPID: helperPID,
                        transactionID: transactionID,
                        token: token
                    )
                } else {
                    status = authority.runDescriptorRequest(
                        helperPID: helperPID,
                        arguments: Array(fields.dropFirst())
                    )
                }
                try D5UpdateBrokerWire.writeLine(status == 0 ? "ok" : "error", to: socket)
            }
        } catch {
            return 1
        }
    }

}

private enum D5DescriptorCommandError: Error {
    case invalidArguments
    case invalidAuthority
    case posix(Int32)
}
#else
struct InstallScriptDescriptorOperations: Sendable {}
#endif

enum InstallScriptBuilder {
    static func script(
        currentPID: Int32,
        currentAppURL: URL,
        backupAppURL: URL,
        context: UpdateReadyInstallContext,
        token: UUID,
        lockRetirementDestination: String,
        openExecutableURL: URL = URL(fileURLWithPath: "/usr/bin/open"),
        launchExecutableURL: URL? = nil,
        swapExecutableURL: URL? = nil,
        completionExecutableURL: URL? = nil,
        moveExecutableURL: URL = URL(fileURLWithPath: "/bin/mv"),
        retirementExecutableURL: URL? = nil,
        parentIdentityAssertions: InstallScriptParentIdentityAssertions? = nil,
        descriptorOperations: InstallScriptDescriptorOperations? = nil,
        descriptorArchiveIdentity: UpdateFilesystemIdentity? = nil,
        parentWaitAttempts: Int = 300,
        parentWaitInterval: Double = 0.2,
        healthCheckAttempts: Int = 300,
        healthCheckInterval: Double = 0.2
    ) -> String {
        precondition(
            parentWaitAttempts > 0 && parentWaitInterval > 0
                && healthCheckAttempts > 0 && healthCheckInterval > 0
        )
        let manifest = context.manifest
        let current = shellQuote(currentAppURL.path)
        let backup = shellQuote(backupAppURL.path)
        let transactionRoot = shellQuote(manifest.downloadRoot.path)
        let archive = shellQuote(manifest.archiveURL.path)
        let staging = shellQuote(manifest.stagingRoot.path)
        let staged = shellQuote(
            manifest.stagingRoot.appendingPathComponent("Nusto.app", isDirectory: true).path
        )
        let script = shellQuote(manifest.installerScriptURL.path)
        let canonicalManifest = shellQuote(context.canonicalManifestURL.path)
        let canonicalLock = shellQuote(
            context.canonicalManifestURL.deletingLastPathComponent().path
        )
        let candidateJournal = shellQuote(context.candidateJournalURL.path)
        let updatesRoot = shellQuote(
            context.canonicalManifestURL.deletingLastPathComponent()
                .deletingLastPathComponent().path
        )
        let installLog = shellQuote(
            context.canonicalManifestURL.deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("install.log").path
        )
        let retiredLock = shellQuote(
            context.canonicalManifestURL.deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent(lockRetirementDestination, isDirectory: true).path
        )
        let retiredManifest = shellQuote(
            context.canonicalManifestURL.deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent(lockRetirementDestination, isDirectory: true)
                .appendingPathComponent("manifest.json").path
        )
        let openExecutable = shellQuote(openExecutableURL.path)
        let launchExecutable = shellQuote(
            (launchExecutableURL ?? currentAppURL
                .appendingPathComponent("Contents/MacOS/Nusto")).path
        )
        let currentSwapExecutable = shellQuote(
            (swapExecutableURL ?? currentAppURL
                .appendingPathComponent("Contents/MacOS/Nusto")).path
        )
        let stagedSwapExecutable = shellQuote(
            (swapExecutableURL ?? manifest.stagingRoot
                .appendingPathComponent("Nusto.app/Contents/MacOS/Nusto")).path
        )
        let completionExecutable = shellQuote(
            (completionExecutableURL ?? currentAppURL
                .appendingPathComponent("Contents/MacOS/Nusto")).path
        )
        let moveExecutable = shellQuote(moveExecutableURL.path)
        let retirementExecutable = shellQuote(
            (retirementExecutableURL ?? currentAppURL
                .appendingPathComponent("Contents/MacOS/Nusto")).path
        )
        let expectedCandidateIdentity = context.candidateJournalIdentity.map {
            "\($0.device):\($0.inode)"
        } ?? "absent"
        let healthMarker = shellQuote(
            manifest.downloadRoot.appendingPathComponent(
                UpdateInstallHealthConfirmationRequest.markerName
            ).path
        )
        let parentAssertionBody: String
        if let parentIdentityAssertions {
            let currentParentTraversal = shellQuote(
                parentIdentityAssertions.currentParentURL.path + "/.."
            )
            let stagingParentTraversal = shellQuote(
                parentIdentityAssertions.stagingParentURL.path + "/.."
            )
            parentAssertionBody = """
              require_directory_identity \(shellQuote(parentIdentityAssertions.currentRootURL.path)) '\(parentIdentityAssertions.currentRootIdentity.device):\(parentIdentityAssertions.currentRootIdentity.inode)' || return 1
              require_directory_identity \(shellQuote(parentIdentityAssertions.currentParentURL.path)) '\(parentIdentityAssertions.currentParentIdentity.device):\(parentIdentityAssertions.currentParentIdentity.inode)' || return 1
              require_directory_identity \(currentParentTraversal) '\(parentIdentityAssertions.currentRootIdentity.device):\(parentIdentityAssertions.currentRootIdentity.inode)' || return 1
              require_directory_identity \(shellQuote(parentIdentityAssertions.updatesRootURL.path)) '\(parentIdentityAssertions.updatesRootIdentity.device):\(parentIdentityAssertions.updatesRootIdentity.inode)' || return 1
              require_directory_identity \(shellQuote(parentIdentityAssertions.stagingParentURL.path)) '\(parentIdentityAssertions.stagingParentIdentity.device):\(parentIdentityAssertions.stagingParentIdentity.inode)' || return 1
              require_directory_identity \(stagingParentTraversal) '\(parentIdentityAssertions.updatesRootIdentity.device):\(parentIdentityAssertions.updatesRootIdentity.inode)' || return 1
              return 0
            """
        } else {
            parentAssertionBody = "  return 0"
        }

        var descriptorFunction = ""
        var currentToBackup = "\(moveExecutable) -- \(current) \(backup)"
        var stagedToCurrent = "\(moveExecutable) -- \(staged) \(current)"
        var currentToStaged = "\(moveExecutable) -- \(current) \(staged)"
        var backupToCurrent = "\(moveExecutable) -- \(backup) \(current)"
        var removeBackup = "/bin/rm -rf -- \(backup)"
        var retainedOldApp = staged
        var removeRetainedOldApp = "/bin/rm -rf -- \(staged)"
        var installReplacement = """
        print -rn -- '\(token.uuidString)' | \(currentSwapExecutable) '\(UpdateInstallAppSwapRequest.argument)' \(updatesRoot) '\(manifest.transactionID.uuidString)' "$$" \(current) \(staged) "$current_identity" "$staged_identity"
        """
        var restoreOldApp = """
          require_evidence_parent_identities || return 1
          current_now="$(identity \(current))" || return 1
          staged_now="$(identity \(staged))" || return 1
          if [[ "$current_now" == "$current_identity" && "$staged_now" == "$staged_identity" ]]; then
            return 0
          fi
          [[ "$current_now" == "$staged_identity" && "$staged_now" == "$current_identity" ]] || return 1
          print -rn -- '\(token.uuidString)' | \(stagedSwapExecutable) '\(UpdateInstallAppSwapRequest.argument)' \(updatesRoot) '\(manifest.transactionID.uuidString)' "$$" \(current) \(staged) "$staged_identity" "$current_identity" || return 1
          require_directory_identity \(current) "$current_identity" || return 1
          require_directory_identity \(staged) "$staged_identity" || return 1
        """
        var removeArchive = "/bin/rm -f -- \(archive)"
        var removeStaging = "/bin/rmdir -- \(staging)"
        var removeScript = "/bin/rm -f -- \(script)"
        var removeTransaction = "/bin/rmdir -- \(transactionRoot)"
        var retirementCommand = "print -rn -- '\(token.uuidString)' | \(retirementExecutable) --internal-retire-update-lock \(updatesRoot) '\(manifest.transactionID.uuidString)' \"$$\""
#if D5_EVIDENCE_HARNESS
        if let descriptorOperations {
            guard let descriptorArchiveIdentity else {
                preconditionFailure("D5 descriptor installation requires a bound archive identity")
            }
            _ = descriptorOperations
            let archiveIdentity = "\(descriptorArchiveIdentity.device):\(descriptorArchiveIdentity.inode)"
            descriptorFunction = """

            d5_broker_request() {
              local reply
              print -r -- "$$ $*" >&\(InstallScriptDescriptorOperations.helperBrokerFD) || return 1
              IFS= read -r reply <&\(InstallScriptDescriptorOperations.helperBrokerFD) || return 1
              [[ "$reply" == 'ok' ]]
            }

            d5_descriptor_operation() { d5_broker_request "$@"; }
            """
            let backupName = shellQuote(backupAppURL.lastPathComponent)
            currentToBackup = "d5_descriptor_operation current-to-backup \(backupName) \"$current_identity\""
            stagedToCurrent = "d5_descriptor_operation staged-to-current \"$staged_identity\""
            currentToStaged = "d5_descriptor_operation current-to-staged \"$staged_identity\""
            backupToCurrent = "d5_descriptor_operation backup-to-current \(backupName) \"$current_identity\""
            removeBackup = "d5_descriptor_operation remove-backup \(backupName) \"$current_identity\""
            retainedOldApp = backup
            removeRetainedOldApp = removeBackup
            installReplacement = """
            \(currentToBackup) && \(stagedToCurrent)
            """
            restoreOldApp = """
              require_evidence_parent_identities || return 1
              if [[ -e \(current) || -L \(current) ]]; then
                require_directory_identity \(current) "$staged_identity" || return 1
                [[ ! -e \(staged) && ! -L \(staged) ]] || return 1
                require_evidence_parent_identities || return 1
                \(currentToStaged) || return 1
              fi
              require_directory_identity \(backup) "$current_identity" || return 1
              [[ ! -e \(current) && ! -L \(current) ]] || return 1
              require_evidence_parent_identities || return 1
              \(backupToCurrent) || return 1
              require_directory_identity \(current) "$current_identity" || return 1
            """
            removeArchive = "d5_descriptor_operation remove-archive '\(archiveIdentity)'"
            removeStaging = "d5_descriptor_operation remove-staging \"$staging_identity\""
            removeScript = "d5_descriptor_operation remove-script \"$script_identity\""
            removeTransaction = "d5_descriptor_operation remove-transaction '\(manifest.transactionID.uuidString)' \"$root_identity\""
            retirementCommand = "d5_broker_request retire '\(manifest.transactionID.uuidString)' '\(token.uuidString)' \"$$\""
        }
#else
        _ = descriptorOperations
        _ = descriptorArchiveIdentity
#endif

        // Production performs the initial swap inside the app process
        // (see HelperScriptUpdateInstaller.installAndRelaunch) before this
        // script runs, so the script only verifies the swapped layout. The
        // D5 evidence harness keeps the broker-driven in-script swap.
        let preflightSwapBody: String
        if descriptorOperations == nil {
            preflightSwapBody = """
            current_identity="$(manifest_value installOriginalAppIdentity.device):$(manifest_value installOriginalAppIdentity.inode)" || exit 1
            require_directory_identity \(staged) "$current_identity" || exit 1
            if [[ -e \(backup) || -L \(backup) ]]; then
              exit 1
            fi
            install_log 'preflight passed, verifying in-app swap result'
            require_evidence_parent_identities || exit 1
            """
        } else {
            preflightSwapBody = """
            current_identity="$(identity \(current))" || exit 1
            [[ "$(manifest_value installOriginalAppIdentity.device):$(manifest_value installOriginalAppIdentity.inode)" == "$current_identity" ]] || exit 1
            require_directory_identity \(current) "$current_identity" || exit 1
            require_directory_identity \(staged) "$staged_identity" || exit 1
            if [[ -e \(backup) || -L \(backup) ]]; then
              exit 1
            fi
            install_log 'preflight passed, invoking swap'
            require_evidence_parent_identities || exit 1
            if ! {
              \(installReplacement)
            }; then
              install_log 'swap failed, restoring old app'
              restore_old_app || exit 1
              exit 1
            fi
            """
        }

        return """
        #!/bin/zsh
        set -u
        \(descriptorFunction)

        install_log() {
          print -r -- "$(/bin/date '+%Y-%m-%d %H:%M:%S') [$$] $*" >> \(installLog) 2>/dev/null || true
        }
        install_log 'install.zsh started'

        identity() {
          /usr/bin/stat -f '%d:%i' -- "$1" 2>/dev/null
        }

        kind() {
          /usr/bin/stat -f '%HT' -- "$1" 2>/dev/null
        }

        manifest_value() {
          /usr/bin/plutil -extract "$1" raw -o - \(canonicalManifest) 2>/dev/null
        }

        health_value() {
          /usr/bin/plutil -extract "$1" raw -o - \(healthMarker) 2>/dev/null
        }

        health_marker_matches() {
          [[ ! -L \(healthMarker) ]] || return 1
          [[ "$(kind \(healthMarker))" == "Regular File" ]] || return 1
          [[ "$(/usr/bin/stat -f '%u' -- \(healthMarker) 2>/dev/null)" == "$EUID" ]] || return 1
          [[ "$(health_value transactionID)" == '\(manifest.transactionID.uuidString)' ]] || return 1
          [[ "$(health_value token)" == '\(token.uuidString)' ]] || return 1
          [[ "$(health_value targetVersion)" == '\(manifest.targetVersion)' ]] || return 1
          [[ "$(health_value processIdentity.pid)" == "$new_pid" ]] || return 1
        }

        child_is_running() {
          local state
          /bin/kill -0 "$new_pid" 2>/dev/null || return 1
          state="$(/bin/ps -p "$new_pid" -o state= 2>/dev/null)"
          state="${state//[[:space:]]/}"
          # kill(0) proves the PID exists. A transient ps inspection failure is
          # not proof of exit; only a positively observed zombie is dead.
          [[ -z "$state" || "$state" != Z* ]]
        }

        stop_exact_child() {
          /bin/kill -TERM "$new_pid" 2>/dev/null || true
          local attempt
          for attempt in {1..25}; do
            /bin/kill -0 "$new_pid" 2>/dev/null || break
            sleep 0.2
          done
          /bin/kill -KILL "$new_pid" 2>/dev/null || true
          wait "$new_pid" 2>/dev/null || true
          return 0
        }

        require_directory_identity() {
          local path="$1"
          local expected="$2"
          [[ ! -L "$path" ]] || return 1
          [[ "$(kind "$path")" == "Directory" ]] || return 1
          [[ "$(identity "$path")" == "$expected" ]] || return 1
          [[ ! -L "$path" ]] || return 1
        }

        require_evidence_parent_identities() {
        \(parentAssertionBody)
        }

        restore_old_app() {
        \(restoreOldApp)
        }

        relaunch_old_on_failure=0
        reopen_old_if_intact() {
          local expected_original
          expected_original="${current_identity:-}"
          if [[ -z "$expected_original" ]]; then
            expected_original="$(manifest_value installOriginalAppIdentity.device):$(manifest_value installOriginalAppIdentity.inode)" || return 0
          fi
          [[ "$(identity \(current))" == "$expected_original" ]] || return 0
          \(openExecutable) \(current) --args '\(UpdateInstallHealthConfirmationRequest.argument)' \(updatesRoot) '\(manifest.transactionID.uuidString)' '\(token.uuidString)' >/dev/null 2>&1 || true
        }
        on_exit() {
          local exit_code=$?
          install_log "exiting code=$exit_code line=$LINENO"
          if [[ "$exit_code" -ne 0 && "$relaunch_old_on_failure" -eq 1 ]]; then
            reopen_old_if_intact
          fi
          return "$exit_code"
        }
        trap on_exit EXIT

        parent_exited=0
        for attempt in {1..\(parentWaitAttempts)}; do
          if ! kill -0 \(currentPID) 2>/dev/null; then
            parent_exited=1
            break
          fi
          sleep \(parentWaitInterval)
        done
        if [[ "$parent_exited" -ne 1 ]]; then
          # The original app is still alive. Reopening it here would create a
          # second instance, so leave the namespace untouched and exit.
          relaunch_old_on_failure=0
          exit 1
        fi
        relaunch_old_on_failure=1
        install_log 'parent exited, running preflight checks'

        expected_lock_identity='\(context.canonicalLockIdentity.device):\(context.canonicalLockIdentity.inode)'
        [[ ! -L \(canonicalLock) ]] || exit 1
        [[ "$(kind \(canonicalLock))" == "Directory" ]] || exit 1
        [[ "$(identity \(canonicalLock))" == "$expected_lock_identity" ]] || exit 1
        [[ ! -L \(canonicalManifest) ]] || exit 1
        [[ "$(kind \(canonicalManifest))" == "Regular File" ]] || exit 1
        manifest_identity="$(identity \(canonicalManifest))" || exit 1
        [[ -n "$manifest_identity" ]] || exit 1
        [[ "$(manifest_value transactionID)" == '\(manifest.transactionID.uuidString)' ]] || exit 1
        [[ "$(manifest_value phase)" == 'installing' ]] || exit 1
        [[ "$(manifest_value installHandoffToken)" == '\(token.uuidString)' ]] || exit 1
        [[ "$(manifest_value owner.pid)" == "$$" ]] || exit 1
        [[ "$(manifest_value downloadRoot)" == '\(manifest.downloadRoot.absoluteString)' ]] || exit 1
        [[ "$(manifest_value archiveURL)" == '\(manifest.archiveURL.absoluteString)' ]] || exit 1
        [[ "$(manifest_value stagingRoot)" == '\(manifest.stagingRoot.absoluteString)' ]] || exit 1
        [[ "$(manifest_value installerScriptURL)" == '\(manifest.installerScriptURL.absoluteString)' ]] || exit 1
        [[ "$(manifest_value installUpdatesRootIdentity.device):$(manifest_value installUpdatesRootIdentity.inode)" == '\(context.updatesRootIdentity.device):\(context.updatesRootIdentity.inode)' ]] || exit 1
        [[ "$(manifest_value installCanonicalLockIdentity.device):$(manifest_value installCanonicalLockIdentity.inode)" == "$expected_lock_identity" ]] || exit 1
        [[ "$(manifest_value installLockRetirementDestination)" == '\(lockRetirementDestination)' ]] || exit 1
        root_identity="$(manifest_value transactionRootIdentity.device):$(manifest_value transactionRootIdentity.inode)" || exit 1
        staging_identity="$(manifest_value stagingRootIdentity.device):$(manifest_value stagingRootIdentity.inode)" || exit 1
        staged_identity="$(manifest_value stagedAppIdentity.device):$(manifest_value stagedAppIdentity.inode)" || exit 1
        script_identity="$(manifest_value installerScriptIdentity.device):$(manifest_value installerScriptIdentity.inode)" || exit 1
        retired_records="$(/usr/bin/plutil -extract retiredLockRecords json -o - \(canonicalManifest) 2>/dev/null)" || exit 1
        carried_quarantine="$(manifest_value hasCarriedQuarantineRecords)" || exit 1
        [[ "$carried_quarantine" == 'true' || "$carried_quarantine" == 'false' ]] || exit 1

        [[ "$(identity \(canonicalManifest))" == "$manifest_identity" ]] || exit 1
        [[ "$(identity \(canonicalLock))" == "$expected_lock_identity" ]] || exit 1
        require_directory_identity \(transactionRoot) "$root_identity" || exit 1
        require_directory_identity \(staging) "$staging_identity" || exit 1
        [[ ! -L \(script) ]] || exit 1
        [[ "$(kind \(script))" == "Regular File" ]] || exit 1
        [[ "$(identity \(script))" == "$script_identity" ]] || exit 1

        require_evidence_parent_identities || exit 1
        [[ ! -e \(healthMarker) && ! -L \(healthMarker) ]] || exit 1
        \(preflightSwapBody)
        require_directory_identity \(current) "$staged_identity" || {
          restore_old_app || exit 1
          exit 1
        }
        require_directory_identity \(retainedOldApp) "$current_identity" || {
          restore_old_app || exit 1
          exit 1
        }
        install_log 'swap verified'

        require_evidence_parent_identities || { restore_old_app || exit 1; exit 1; }
        \(launchExecutable) '\(UpdateInstallHealthConfirmationRequest.argument)' \(updatesRoot) '\(manifest.transactionID.uuidString)' '\(token.uuidString)' &
        new_pid=$!
        [[ "$new_pid" == <-> && "$new_pid" -gt 0 ]] || {
          restore_old_app || exit 1
          exit 1
        }
        install_log "health child launched pid=$new_pid"

        health_marker_seen=0
        for attempt in {1..\(healthCheckAttempts)}; do
          if health_marker_matches && child_is_running; then
            health_marker_seen=1
          fi
          child_is_running || break
          sleep \(healthCheckInterval)
        done
        health_confirmed=0
        if [[ "$health_marker_seen" -eq 1 ]] && health_marker_matches && child_is_running; then
          health_confirmed=1
        fi
        if [[ "$health_confirmed" -ne 1 ]]; then
          install_log "health confirmation failed (marker_seen=$health_marker_seen), rolling back"
          stop_exact_child || exit 1
          restore_old_app || exit 1
          relaunch_old_on_failure=0
          \(openExecutable) \(current) --args '\(UpdateInstallHealthConfirmationRequest.argument)' \(updatesRoot) '\(manifest.transactionID.uuidString)' '\(token.uuidString)' >/dev/null 2>&1 || exit 1
          exit 1
        fi
        install_log 'health confirmed, completing install'
        if ! print -rn -- '\(token.uuidString)' | \(completionExecutable) '\(UpdateInstallCompletionRequest.argument)' \(updatesRoot) '\(manifest.transactionID.uuidString)' "$$" "$new_pid"; then
          install_log 'complete-install failed, rolling back'
          stop_exact_child || exit 1
          restore_old_app || exit 1
          relaunch_old_on_failure=0
          \(openExecutable) \(current) --args '\(UpdateInstallHealthConfirmationRequest.argument)' \(updatesRoot) '\(manifest.transactionID.uuidString)' '\(token.uuidString)' >/dev/null 2>&1 || exit 1
          exit 1
        fi
        manifest_identity="$(identity \(canonicalManifest))" || exit 1
        disown %1 2>/dev/null || true

        require_directory_identity \(retainedOldApp) "$current_identity" || exit 1
        require_evidence_parent_identities || exit 1
        health_marker_identity="$(identity \(healthMarker))" || exit 1
        [[ -n "$health_marker_identity" ]] || exit 1
        health_marker_matches || exit 1
        [[ "$(identity \(healthMarker))" == "$health_marker_identity" ]] || exit 1
        /bin/rm -f -- \(healthMarker) || exit 1
        \(removeRetainedOldApp) || exit 1
        if [[ -e \(archive) || -L \(archive) ]]; then
          [[ ! -L \(archive) && "$(kind \(archive))" == 'Regular File' ]] || exit 1
          \(removeArchive) || exit 1
        fi
        \(removeStaging) || exit 1
        [[ "$(identity \(script))" == "$script_identity" ]] || exit 1
        \(removeScript) || exit 1
        \(removeTransaction) || exit 1

        preserve_lock=\(context.hasUnresolvedCandidateRecords ? 1 : 0)
        [[ "$carried_quarantine" == 'false' ]] || preserve_lock=1
        [[ "$retired_records" == '[]' ]] || preserve_lock=1
        if [[ '\(expectedCandidateIdentity)' == 'absent' ]]; then
          [[ ! -e \(candidateJournal) && ! -L \(candidateJournal) ]] || preserve_lock=1
        else
          if [[ -L \(candidateJournal) || "$(kind \(candidateJournal))" != 'Regular File' || "$(identity \(candidateJournal))" != '\(expectedCandidateIdentity)' ]]; then
            preserve_lock=1
          elif [[ "$(/usr/bin/plutil -extract records json -o - \(candidateJournal) 2>/dev/null)" != '[]' ]]; then
            preserve_lock=1
          fi
        fi

        if [[ "$preserve_lock" -eq 0 ]]; then
          [[ "$(identity \(canonicalLock))" == "$expected_lock_identity" ]] || exit 1
          [[ "$(identity \(canonicalManifest))" == "$manifest_identity" ]] || exit 1
          lock_entries=(\(canonicalLock)/*(DN))
          [[ "${#lock_entries[@]}" -eq 1 && "${lock_entries[1]}" == \(canonicalManifest) ]] || exit 1
          \(retirementCommand) || exit 1
          [[ ! -e \(canonicalLock) && ! -L \(canonicalLock) ]] || exit 1
          require_directory_identity \(retiredLock) "$expected_lock_identity" || exit 1
          [[ ! -L \(retiredManifest) && "$(kind \(retiredManifest))" == 'Regular File' ]] || exit 1
          [[ "$(identity \(retiredManifest))" == "$manifest_identity" ]] || exit 1
        fi
        install_log 'install.zsh completed'
        """
    }

    static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}

protocol UpdateInstallProcessLaunching: AnyObject {
    func launch(scriptURL: URL) throws -> any LaunchedUpdateHelper
}

protocol LaunchedUpdateHelper: AnyObject {
    var identity: UpdateProcessIdentity { get }
    func terminate()
    func waitUntilExit()
}

protocol UpdateInstallProcessRunning: AnyObject {
    var executableURL: URL? { get set }
    var arguments: [String]? { get set }
    var processIdentifier: Int32 { get }
    func run() throws
    func terminate()
    func waitUntilExit()
}

extension Process: UpdateInstallProcessRunning {}

final class ZshUpdateInstallProcessLauncher: UpdateInstallProcessLaunching {
    private let processFactory: () -> any UpdateInstallProcessRunning
    private let identityLookup: (Int32) -> UpdateProcessIdentity?

    init(
        processFactory: @escaping () -> any UpdateInstallProcessRunning = { Process() },
        identityLookup: @escaping (Int32) -> UpdateProcessIdentity? = UpdateProcessIdentity.lookup
    ) {
        self.processFactory = processFactory
        self.identityLookup = identityLookup
    }

    func launch(scriptURL: URL) throws -> any LaunchedUpdateHelper {
        let process = processFactory()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [scriptURL.path]
        try process.run()
        guard let identity = identityLookup(process.processIdentifier) else {
            process.terminate()
            process.waitUntilExit()
            throw UpdateInstallerError.scriptLaunchFailed("helper process identity is unavailable")
        }
        return ProcessLaunchedUpdateHelper(process: process, identity: identity)
    }
}

private final class ProcessLaunchedUpdateHelper: LaunchedUpdateHelper {
    let identity: UpdateProcessIdentity
    private let process: any UpdateInstallProcessRunning

    init(process: any UpdateInstallProcessRunning, identity: UpdateProcessIdentity) {
        self.process = process
        self.identity = identity
    }

    func terminate() {
        process.terminate()
    }

    func waitUntilExit() {
        process.waitUntilExit()
    }
}

struct UpdateInstallerScriptSystemCalls: @unchecked Sendable {
    var fchmod: (Int32, mode_t) -> Int32
    var write: (Int32, UnsafeRawPointer?, Int) -> Int
    var fsync: (Int32) -> Int32
    var fstat: (Int32, UnsafeMutablePointer<stat>) -> Int32
    var fstatat: (Int32, UnsafePointer<CChar>, UnsafeMutablePointer<stat>, Int32) -> Int32
    var unlinkat: (Int32, UnsafePointer<CChar>, Int32) -> Int32

    static let live = UpdateInstallerScriptSystemCalls(
        fchmod: { Darwin.fchmod($0, $1) },
        write: { Darwin.write($0, $1, $2) },
        fsync: { Darwin.fsync($0) },
        fstat: { Darwin.fstat($0, $1) },
        fstatat: { Darwin.fstatat($0, $1, $2, $3) },
        unlinkat: { Darwin.unlinkat($0, $1, $2) }
    )
}

struct UpdateInstallerScriptDescriptors: Sendable {
    let root: Int32
    let script: Int32
    let transactionRootIdentity: UpdateFilesystemIdentity
}

final class HelperScriptUpdateInstaller: UpdateInstalling {
    private let currentAppURLProvider: () -> URL?
    private let processIDProvider: () -> Int32
    private let processLauncher: UpdateInstallProcessLaunching
    private let appTerminator: @MainActor () -> Void
    private let scriptSystemCalls: UpdateInstallerScriptSystemCalls
    private let openExecutableURL: URL
    private let moveExecutableURL: URL
    private let installationAuthorityCheck: () -> Bool
    private let parentIdentityAssertionsProvider: (
        UpdateReadyInstallContext
    ) -> InstallScriptParentIdentityAssertions?
    private let descriptorOperations: InstallScriptDescriptorOperations?

    init(
        currentAppURLProvider: @escaping () -> URL? = { Bundle.main.bundleURL },
        processIDProvider: @escaping () -> Int32 = { ProcessInfo.processInfo.processIdentifier },
        processLauncher: UpdateInstallProcessLaunching = ZshUpdateInstallProcessLauncher(),
        appTerminator: @escaping @MainActor () -> Void = { NSApp.terminate(nil) },
        scriptSystemCalls: UpdateInstallerScriptSystemCalls = .live,
        openExecutableURL: URL = URL(fileURLWithPath: "/usr/bin/open"),
        moveExecutableURL: URL = URL(fileURLWithPath: "/bin/mv"),
        installationAuthorityCheck: @escaping () -> Bool = {
            guard let current = UpdateProcessIdentity.current(),
                  case .exactlyCurrent(let exact)
                    = LiveUpdateInstanceChecker(
                        bundleIdentifier: Bundle.main.bundleIdentifier
                    ).status(current: current) else {
                return false
            }
            return exact == current
        },
        parentIdentityAssertionsProvider: @escaping (
            UpdateReadyInstallContext
        ) -> InstallScriptParentIdentityAssertions? = { _ in nil },
        descriptorOperations: InstallScriptDescriptorOperations? = nil
    ) {
        self.currentAppURLProvider = currentAppURLProvider
        self.processIDProvider = processIDProvider
        self.processLauncher = processLauncher
        self.appTerminator = appTerminator
        self.scriptSystemCalls = scriptSystemCalls
        self.openExecutableURL = openExecutableURL
        self.moveExecutableURL = moveExecutableURL
        self.installationAuthorityCheck = installationAuthorityCheck
        self.parentIdentityAssertionsProvider = parentIdentityAssertionsProvider
        self.descriptorOperations = descriptorOperations
    }

    func installAndRelaunch(
        ready: UpdateReady,
        lease: UpdateTransactionLease
    ) async throws {
        guard let currentAppURL = currentAppURLProvider() else {
            throw UpdateInstallerError.missingCurrentAppURL
        }
        let context: UpdateReadyInstallContext
        do {
            context = try await lease.readyInstallContext()
        } catch {
            throw UpdateInstallerError.scriptLaunchFailed(error.localizedDescription)
        }
        let manifest = context.manifest
        let expectedStagedAppURL = manifest.stagingRoot
            .appendingPathComponent("Nusto.app", isDirectory: true)
            .standardizedFileURL
        guard manifest.targetVersion == ready.targetVersion,
              ready.stagedAppURL.standardizedFileURL == expectedStagedAppURL,
              manifest.installerScriptURL.deletingLastPathComponent().standardizedFileURL
                == manifest.downloadRoot.standardizedFileURL,
              manifest.installerScriptURL.lastPathComponent == "install.zsh" else {
            throw UpdateInstallerError.scriptLaunchFailed("ready transaction did not match installer paths")
        }
        guard let stagingIdentity = directoryIdentity(at: manifest.stagingRoot),
              let stagedAppIdentity = directoryIdentity(at: ready.stagedAppURL),
              let originalAppIdentity = directoryIdentity(at: currentAppURL),
              originalAppIdentity.device == stagedAppIdentity.device,
              originalAppIdentity != stagedAppIdentity else {
            throw UpdateInstallerError.missingStagedApp(ready.stagedAppURL)
        }
        guard installationAuthorityCheck() else {
            throw UpdateInstallerError.scriptLaunchFailed(
                "another app instance is active"
            )
        }

        let currentPID = processIDProvider()
        let backupAppURL = backupAppURL(
            currentAppURL: currentAppURL,
            targetVersion: ready.targetVersion,
            currentPID: currentPID
        )
        let token = UUID()
        let lockRetirementDestination = ".transaction-retired-\(UUID().uuidString)"
        let createdScript: CreatedInstallerScript
        do {
            let script = InstallScriptBuilder.script(
                currentPID: currentPID,
                currentAppURL: currentAppURL,
                backupAppURL: backupAppURL,
                context: context,
                token: token,
                lockRetirementDestination: lockRetirementDestination,
                openExecutableURL: openExecutableURL,
                moveExecutableURL: moveExecutableURL,
                parentIdentityAssertions: parentIdentityAssertionsProvider(context),
                descriptorOperations: descriptorOperations,
                descriptorArchiveIdentity: try descriptorOperations.map { _ in
                    try fileIdentity(at: manifest.archiveURL, kind: mode_t(S_IFREG))
                }
            )
            createdScript = try await createExclusiveScript(
                at: manifest.installerScriptURL,
                manifest: manifest,
                lease: lease,
                script: script
            )
        } catch let error as UpdateInstallerError {
            throw error
        } catch {
            throw UpdateInstallerError.scriptLaunchFailed(error.localizedDescription)
        }

        let helper: any LaunchedUpdateHelper
        do {
            helper = try processLauncher.launch(scriptURL: manifest.installerScriptURL)
        } catch {
            try await removeRetryableScript(
                createdScript.scriptIdentity,
                lease: lease,
                originalError: error
            )
            throw UpdateInstallerError.scriptLaunchFailed(error.localizedDescription)
        }

        do {
            try await lease.handoffForInstall(
                to: helper.identity,
                token: token,
                transactionRootIdentity: createdScript.transactionRootIdentity,
                stagingRootIdentity: stagingIdentity,
                stagedAppIdentity: stagedAppIdentity,
                originalAppIdentity: originalAppIdentity,
                installerScriptIdentity: createdScript.scriptIdentity,
                updatesRootIdentity: context.updatesRootIdentity,
                canonicalLockIdentity: context.canonicalLockIdentity,
                lockRetirementDestination: lockRetirementDestination
            )
        } catch {
            helper.terminate()
            helper.waitUntilExit()
            try await removeRetryableScript(
                createdScript.scriptIdentity,
                lease: lease,
                originalError: error
            )
            throw UpdateInstallerError.scriptLaunchFailed(error.localizedDescription)
        }

        // Enterprise-managed hosts can deny the script-spawned CLI swap
        // helper (a zsh child piping a token into the app binary) from
        // modifying /Applications, while the same renameatx_np is permitted
        // inside the app process. Perform the initial swap here, before
        // terminating; the script only verifies the swapped layout and
        // drives the health check. The D5 evidence harness keeps its
        // broker-driven in-script swap.
        if descriptorOperations == nil {
            let swapStatus = UpdateInstallAppSwapCommand(
                request: UpdateInstallAppSwapRequest(
                    root: manifest.downloadRoot
                        .deletingLastPathComponent().standardizedFileURL,
                    transactionID: manifest.transactionID,
                    token: token,
                    helperPID: helper.identity.pid,
                    currentAppURL: currentAppURL,
                    stagedAppURL: expectedStagedAppURL,
                    expectedCurrentIdentity: originalAppIdentity,
                    expectedStagedIdentity: stagedAppIdentity
                ),
                runningBundleURL: currentAppURL
            ).run()
            guard swapStatus == 0 else {
                helper.terminate()
                helper.waitUntilExit()
                throw UpdateInstallerError.swapFailed(
                    "initial swap of \(currentAppURL.path) was rejected"
                )
            }
        }

        appTerminator()
    }

    private func removeRetryableScript(
        _ identity: UpdateFilesystemIdentity,
        lease: UpdateTransactionLease,
        originalError: Error
    ) async throws {
        do {
            try await lease.removeInstallerScriptIfStillReady(identity: identity)
        } catch {
            throw UpdateInstallerError.installStateUncertain(
                "\(originalError.localizedDescription); cleanup: \(error.localizedDescription)"
            )
        }
    }

    private func createExclusiveScript(
        at scriptURL: URL,
        manifest: UpdateTransactionManifest,
        lease: UpdateTransactionLease,
        script: String
    ) async throws -> CreatedInstallerScript {
        guard scriptURL.standardizedFileURL == manifest.installerScriptURL.standardizedFileURL else {
            throw UpdateInstallerError.scriptLaunchFailed("installer script path changed")
        }
        guard let ownership = manifest.quarantineRecords.first(where: {
            $0.originalRelativeName == manifest.transactionID.uuidString
        }), ownership.device != 0, ownership.inode != 0 else {
            throw UpdateInstallerError.scriptLaunchFailed("transaction ownership record is missing")
        }
        let rootDescriptor = manifest.downloadRoot.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard rootDescriptor >= 0 else {
            throw POSIXInstallerFailure(code: errno)
        }
        defer { _ = Darwin.close(rootDescriptor) }
        let rootIdentity = try descriptorIdentity(
            rootDescriptor,
            systemCalls: scriptSystemCalls
        )
        guard rootIdentity.device == ownership.device,
              rootIdentity.inode == ownership.inode else {
            throw UpdateInstallerError.scriptLaunchFailed("transaction root identity changed")
        }
        let scriptDescriptor = "install.zsh".withCString {
            Darwin.openat(
                rootDescriptor,
                $0,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                S_IRUSR | S_IWUSR | S_IXUSR
            )
        }
        guard scriptDescriptor >= 0 else {
            throw POSIXInstallerFailure(code: errno)
        }
        defer { _ = Darwin.close(scriptDescriptor) }
        do {
            guard scriptSystemCalls.fchmod(scriptDescriptor, S_IRWXU) == 0 else {
                throw POSIXInstallerFailure(code: errno)
            }
            let data = Data(script.utf8)
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let count = scriptSystemCalls.write(
                        scriptDescriptor,
                        bytes.baseAddress!.advanced(by: offset),
                        bytes.count - offset
                    )
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw POSIXInstallerFailure(code: errno)
                    }
                    if count == 0 {
                        throw POSIXInstallerFailure(code: EIO)
                    }
                    offset += count
                }
            }
            guard scriptSystemCalls.fsync(scriptDescriptor) == 0,
                  scriptSystemCalls.fsync(rootDescriptor) == 0 else {
                throw POSIXInstallerFailure(code: errno)
            }
            let scriptIdentity = try descriptorIdentity(
                scriptDescriptor,
                systemCalls: scriptSystemCalls
            )
            let finalRootIdentity = try descriptorIdentity(
                rootDescriptor,
                systemCalls: scriptSystemCalls
            )
            guard finalRootIdentity == rootIdentity else {
                throw UpdateInstallerError.scriptLaunchFailed(
                    "transaction root identity changed during script creation"
                )
            }
            return CreatedInstallerScript(
                scriptIdentity: scriptIdentity,
                transactionRootIdentity: finalRootIdentity
            )
        } catch {
            let primaryError = error
            do {
                let cleanupRootIdentity = try descriptorIdentity(
                    rootDescriptor,
                    systemCalls: scriptSystemCalls
                )
                let cleanupScriptIdentity = try descriptorIdentity(
                    scriptDescriptor,
                    systemCalls: scriptSystemCalls
                )
                guard cleanupRootIdentity == rootIdentity else {
                    throw UpdateInstallerError.scriptLaunchFailed(
                        "transaction root identity changed before script cleanup"
                    )
                }
                try await lease.removeInstallerScriptIfStillReady(
                    identity: cleanupScriptIdentity,
                    descriptors: UpdateInstallerScriptDescriptors(
                        root: rootDescriptor,
                        script: scriptDescriptor,
                        transactionRootIdentity: cleanupRootIdentity
                    ),
                    systemCalls: scriptSystemCalls
                )
            } catch {
                throw UpdateInstallerError.installStateUncertain(
                    "\(primaryError.localizedDescription); cleanup: \(error.localizedDescription)"
                )
            }
            throw primaryError
        }
    }

    private func directoryIdentity(at url: URL) -> UpdateFilesystemIdentity? {
        var info = stat()
        guard url.path.withCString({ Darwin.lstat($0, &info) }) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR else {
            return nil
        }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }

    private func fileIdentity(at url: URL, kind: mode_t) throws -> UpdateFilesystemIdentity {
        var info = stat()
        guard url.path.withCString({ Darwin.lstat($0, &info) }) == 0,
              info.st_uid == getuid(),
              info.st_mode & mode_t(S_IFMT) == kind else {
            throw UpdateInstallerError.scriptLaunchFailed("descriptor artifact identity is unavailable")
        }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }

    private func descriptorIdentity(
        _ descriptor: Int32,
        systemCalls: UpdateInstallerScriptSystemCalls
    ) throws -> UpdateFilesystemIdentity {
        var info = stat()
        guard systemCalls.fstat(descriptor, &info) == 0 else {
            throw POSIXInstallerFailure(code: errno)
        }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }

    private func backupAppURL(currentAppURL: URL, targetVersion: String, currentPID: Int32) -> URL {
        let sanitizedVersion = targetVersion.map { character in
            character.isASCIIAlphanumeric || character == "." || character == "-" || character == "_"
                ? character
                : "_"
        }
        let versionComponent = String(sanitizedVersion).isEmpty ? "unknown" : String(sanitizedVersion)
        let suffix = "\(versionComponent)-\(currentPID)-\(UUID().uuidString)"
        return currentAppURL
            .deletingLastPathComponent()
            .appendingPathComponent("\(currentAppURL.lastPathComponent).backup-\(suffix)", isDirectory: true)
    }
}

private struct CreatedInstallerScript {
    let scriptIdentity: UpdateFilesystemIdentity
    let transactionRootIdentity: UpdateFilesystemIdentity
}

private struct POSIXInstallerFailure: LocalizedError {
    let code: Int32
    var reason: String? = nil
    var errorDescription: String? {
        if let reason {
            return "\(reason): \(String(cString: strerror(code)))"
        }
        return String(cString: strerror(code))
    }
}

private extension Character {
    var isASCIIAlphanumeric: Bool {
        guard unicodeScalars.count == 1,
              let value = unicodeScalars.first?.value else {
            return false
        }
        return (48...57).contains(value)
            || (65...90).contains(value)
            || (97...122).contains(value)
    }
}
