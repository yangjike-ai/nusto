import AppKit
import Darwin
import Foundation

struct UpdatePersistentFilesystemIdentity: Codable, Equatable, Sendable {
    let volumeUUID: String
    let fileID: UInt64
}

protocol UpdatePersistentFilesystemIdentityProviding {
    func bootSessionID() -> String?
    func identity(for descriptor: Int32) -> UpdatePersistentFilesystemIdentity?
}

struct LiveUpdatePersistentFilesystemIdentityProvider:
    UpdatePersistentFilesystemIdentityProviding
{
    func bootSessionID() -> String? {
        var size = 0
        guard Darwin.sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0,
              size > 1 else {
            return nil
        }
        var bytes = [CChar](repeating: 0, count: size)
        let result = bytes.withUnsafeMutableBufferPointer { buffer in
            Darwin.sysctlbyname(
                "kern.bootsessionuuid",
                buffer.baseAddress,
                &size,
                nil,
                0
            )
        }
        guard result == 0 else { return nil }
        return String(cString: bytes)
    }

    func identity(for descriptor: Int32) -> UpdatePersistentFilesystemIdentity? {
        guard let volumeUUID = volumeUUID(for: descriptor),
              let fileID = fileID(for: descriptor),
              fileID != 0 else {
            return nil
        }
        return UpdatePersistentFilesystemIdentity(
            volumeUUID: volumeUUID,
            fileID: fileID
        )
    }

    private func volumeUUID(for descriptor: Int32) -> String? {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.volattr = UInt32(ATTR_VOL_INFO) | UInt32(ATTR_VOL_UUID)
        guard let value = attributeValue(
            descriptor: descriptor,
            attributes: &attributes,
            capacity: 64
        ), value.count >= 16 else {
            return nil
        }
        return value.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func fileID(for descriptor: Int32) -> UInt64? {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = UInt32(ATTR_CMN_FILEID)
        guard let value = attributeValue(
            descriptor: descriptor,
            attributes: &attributes,
            capacity: 32
        ), value.count >= MemoryLayout<UInt64>.size else {
            return nil
        }
        return value.withUnsafeBytes {
            $0.loadUnaligned(as: UInt64.self)
        }
    }

    private func attributeValue(
        descriptor: Int32,
        attributes: inout attrlist,
        capacity: Int
    ) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: capacity)
        let result = buffer.withUnsafeMutableBytes { rawBuffer in
            Darwin.fgetattrlist(
                descriptor,
                &attributes,
                rawBuffer.baseAddress,
                rawBuffer.count,
                0
            )
        }
        guard result == 0 else { return nil }
        let reportedLength = buffer.withUnsafeBytes {
            Int($0.loadUnaligned(as: UInt32.self))
        }
        guard reportedLength >= MemoryLayout<UInt32>.size,
              reportedLength <= buffer.count else {
            return nil
        }
        return Array(buffer[MemoryLayout<UInt32>.size..<reportedLength])
    }
}

struct UpdateRootSessionMarker: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let bootSessionID: String
    let persistentRootIdentity: UpdatePersistentFilesystemIdentity
    let runtimeRootIdentity: UpdateFilesystemIdentity

    init(
        bootSessionID: String,
        persistentRootIdentity: UpdatePersistentFilesystemIdentity,
        runtimeRootIdentity: UpdateFilesystemIdentity
    ) {
        schemaVersion = Self.currentSchemaVersion
        self.bootSessionID = bootSessionID
        self.persistentRootIdentity = persistentRootIdentity
        self.runtimeRootIdentity = runtimeRootIdentity
    }
}

enum UpdateBootstrapRootRecoveryDisposition: Equatable {
    case ready
    case isolated(URL)
    case blocked
}

enum UpdateBootstrapRootRecoveryEvent {
    case afterIsolationBeforeFreshRootCreation
}

enum UpdateBootstrapRootRecovery {
    private static let markerName = ".root-session.json"
    private static let lockName = ".transaction-lock"
    private static let stateNames = [
        lockName,
        ".transaction-candidates.json",
        ".transaction-candidates.capture.json",
        ".update-finalization.json",
        ".legacy-update-sweep.json"
    ]

    static func prepare(
        root suppliedRoot: URL,
        currentVersion: String,
        currentIdentity: UpdateProcessIdentity,
        identityChecker: UpdateProcessIdentityChecking,
        instanceChecker: UpdateInstanceChecking,
        persistentIdentityProvider: UpdatePersistentFilesystemIdentityProviding,
        currentAppIsTrusted: () -> Bool,
        observe: (UpdateBootstrapRootRecoveryEvent) throws -> Void = { _ in }
    ) -> UpdateBootstrapRootRecoveryDisposition {
        do {
            return try prepareOrThrow(
                root: suppliedRoot,
                currentVersion: currentVersion,
                currentIdentity: currentIdentity,
                identityChecker: identityChecker,
                instanceChecker: instanceChecker,
                persistentIdentityProvider: persistentIdentityProvider,
                currentAppIsTrusted: currentAppIsTrusted,
                observe: observe
            )
        } catch {
            return .blocked
        }
    }

    private static func prepareOrThrow(
        root suppliedRoot: URL,
        currentVersion: String,
        currentIdentity: UpdateProcessIdentity,
        identityChecker: UpdateProcessIdentityChecking,
        instanceChecker: UpdateInstanceChecking,
        persistentIdentityProvider: UpdatePersistentFilesystemIdentityProviding,
        currentAppIsTrusted: () -> Bool,
        observe: (UpdateBootstrapRootRecoveryEvent) throws -> Void
    ) throws -> UpdateBootstrapRootRecoveryDisposition {
        let root = suppliedRoot.standardizedFileURL
        guard root.isFileURL,
              root.path.hasPrefix("/"),
              root.path != "/",
              !root.lastPathComponent.isEmpty else {
            throw POSIXError(.EINVAL)
        }
        let parent = root.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parent,
            withIntermediateDirectories: true
        )
        let parentDescriptor = parent.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard parentDescriptor >= 0 else { throw POSIXError.current() }
        defer { _ = Darwin.close(parentDescriptor) }
        let bootstrapGateDescriptor = try acquireBootstrapGate(
            parentDescriptor: parentDescriptor
        )
        defer {
            _ = flock(bootstrapGateDescriptor, LOCK_UN)
            _ = Darwin.close(bootstrapGateDescriptor)
        }

        let rootName = root.lastPathComponent
        try createRootIfMissing(named: rootName, parentDescriptor: parentDescriptor)
        let rootDescriptor = try openPinnedRoot(
            named: rootName,
            parentDescriptor: parentDescriptor
        )
        defer { _ = Darwin.close(rootDescriptor) }

        guard let bootSessionID = persistentIdentityProvider.bootSessionID(),
              let persistentIdentity = persistentIdentityProvider.identity(
                for: rootDescriptor
              ) else {
            throw POSIXError(.ENOTSUP)
        }
        let runtimeIdentity = try filesystemIdentity(for: rootDescriptor)
        let currentMarker = UpdateRootSessionMarker(
            bootSessionID: bootSessionID,
            persistentRootIdentity: persistentIdentity,
            runtimeRootIdentity: runtimeIdentity
        )
        let hasState = try stateNames.contains {
            try entryExists(named: $0, directoryDescriptor: rootDescriptor)
        }

        guard hasState else {
            try writeMarker(
                currentMarker,
                directoryDescriptor: rootDescriptor,
                replacing: try entryExists(
                    named: markerName,
                    directoryDescriptor: rootDescriptor
                )
            )
            return .ready
        }

        let persistedMarker = try readMarker(from: rootDescriptor)
        if let persistedMarker {
            guard persistedMarker.schemaVersion == UpdateRootSessionMarker.currentSchemaVersion,
                  persistedMarker.persistentRootIdentity == persistentIdentity else {
                return .blocked
            }
            let sessionChanged = persistedMarker.bootSessionID != bootSessionID
            let runtimeChanged = persistedMarker.runtimeRootIdentity != runtimeIdentity
            guard runtimeChanged else {
                if sessionChanged {
                    try writeMarker(
                        currentMarker,
                        directoryDescriptor: rootDescriptor,
                        replacing: true
                    )
                }
                return .ready
            }
            guard sessionChanged else {
                return .blocked
            }
            guard canIsolate(
                rootDescriptor: rootDescriptor,
                currentIdentity: currentIdentity,
                identityChecker: identityChecker,
                instanceChecker: instanceChecker,
                currentAppIsTrusted: currentAppIsTrusted
            ) else {
                return .blocked
            }
        } else {
            if try canIsolateLegacyInstallingTransaction(
                rootDescriptor: rootDescriptor,
                currentVersion: currentVersion,
                currentIdentity: currentIdentity,
                identityChecker: identityChecker,
                instanceChecker: instanceChecker,
                currentAppIsTrusted: currentAppIsTrusted
            ) {
                // A pre-marker installer completed under an older build.
                // Isolate its stale device-bound evidence before creating a
                // fresh root.
            } else if try canAdoptLegacyNonInstallingState(
                rootDescriptor: rootDescriptor,
                currentIdentity: currentIdentity,
                identityChecker: identityChecker,
                instanceChecker: instanceChecker,
                currentAppIsTrusted: currentAppIsTrusted
            ) {
                try writeMarker(
                    currentMarker,
                    directoryDescriptor: rootDescriptor,
                    replacing: false
                )
                return .ready
            } else {
                return .blocked
            }
        }

        let recoveryURL = try isolateRoot(
            root: root,
            rootName: rootName,
            parentDescriptor: parentDescriptor,
            expectedIdentity: runtimeIdentity,
            observe: observe
        )
        let freshRootDescriptor = try openPinnedRoot(
            named: rootName,
            parentDescriptor: parentDescriptor
        )
        defer { _ = Darwin.close(freshRootDescriptor) }
        guard let freshPersistentIdentity = persistentIdentityProvider.identity(
            for: freshRootDescriptor
        ) else {
            throw POSIXError(.ENOTSUP)
        }
        let freshMarker = UpdateRootSessionMarker(
            bootSessionID: bootSessionID,
            persistentRootIdentity: freshPersistentIdentity,
            runtimeRootIdentity: try filesystemIdentity(for: freshRootDescriptor)
        )
        try writeMarker(
            freshMarker,
            directoryDescriptor: freshRootDescriptor,
            replacing: false
        )
        guard Darwin.fsync(parentDescriptor) == 0 else {
            throw POSIXError.current()
        }
        return .isolated(recoveryURL)
    }

    private static func canIsolate(
        rootDescriptor: Int32,
        currentIdentity: UpdateProcessIdentity,
        identityChecker: UpdateProcessIdentityChecking,
        instanceChecker: UpdateInstanceChecking,
        currentAppIsTrusted: () -> Bool
    ) -> Bool {
        guard currentAppIsTrusted(),
              case .exactlyCurrent(let exactIdentity) = instanceChecker.status(
                current: currentIdentity
              ),
              exactIdentity == currentIdentity else {
            return false
        }
        do {
            guard let manifest = try transactionManifest(
                rootDescriptor: rootDescriptor
            ) else {
                return true
            }
            if manifest.phase == .installing,
               manifest.installOriginalAppIdentity != nil,
               manifest.stagedAppIdentity != nil,
               manifest.installHandoffToken != nil {
                return false
            }
            return processIsGone(
                manifest.owner,
                identityChecker: identityChecker
            )
        } catch {
            return false
        }
    }

    private static func canIsolateLegacyInstallingTransaction(
        rootDescriptor: Int32,
        currentVersion: String,
        currentIdentity: UpdateProcessIdentity,
        identityChecker: UpdateProcessIdentityChecking,
        instanceChecker: UpdateInstanceChecking,
        currentAppIsTrusted: () -> Bool
    ) throws -> Bool {
        guard currentAppIsTrusted(),
              UpdateSemanticVersion.isValidNumericDotVersion(currentVersion),
              case .exactlyCurrent(let exactIdentity) = instanceChecker.status(
                current: currentIdentity
              ),
              exactIdentity == currentIdentity,
              let manifest = try transactionManifest(
                rootDescriptor: rootDescriptor
              ),
              manifest.phase == .installing,
              UpdateSemanticVersion.isValidNumericDotVersion(
                manifest.targetVersion
              ),
              UpdateSemanticVersion(currentVersion)
                >= UpdateSemanticVersion(manifest.targetVersion),
              processIsGone(
                manifest.owner,
                identityChecker: identityChecker
              ) else {
            return false
        }
        return true
    }

    private static func canAdoptLegacyNonInstallingState(
        rootDescriptor: Int32,
        currentIdentity: UpdateProcessIdentity,
        identityChecker: UpdateProcessIdentityChecking,
        instanceChecker: UpdateInstanceChecking,
        currentAppIsTrusted: () -> Bool
    ) throws -> Bool {
        guard currentAppIsTrusted(),
              case .exactlyCurrent(let exactIdentity) = instanceChecker.status(
                current: currentIdentity
              ),
              exactIdentity == currentIdentity else {
            return false
        }
        guard let manifest = try transactionManifest(
            rootDescriptor: rootDescriptor
        ) else {
            return true
        }
        guard manifest.phase != .installing else {
            return false
        }
        return processIsGone(
            manifest.owner,
            identityChecker: identityChecker
        )
    }

    private static func processIsGone(
        _ owner: UpdateProcessIdentity,
        identityChecker: UpdateProcessIdentityChecking
    ) -> Bool {
        switch identityChecker.status(for: owner.pid) {
        case .absent:
            return true
        case .live(let identity):
            return identity != owner
        case .unknown:
            return false
        }
    }

    private static func transactionManifest(
        rootDescriptor: Int32
    ) throws -> UpdateTransactionManifest? {
        var lockInfo = stat()
        let lockResult = lockName.withCString {
            Darwin.fstatat(
                rootDescriptor,
                $0,
                &lockInfo,
                AT_SYMLINK_NOFOLLOW
            )
        }
        if lockResult != 0 {
            guard errno == ENOENT else { throw POSIXError.current() }
            return nil
        }
        guard (lockInfo.st_mode & S_IFMT) == S_IFDIR else {
            throw POSIXError(.EINVAL)
        }
        let lockDescriptor = lockName.withCString {
            Darwin.openat(
                rootDescriptor,
                $0,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            )
        }
        guard lockDescriptor >= 0 else { throw POSIXError.current() }
        defer { _ = Darwin.close(lockDescriptor) }
        let manifestDescriptor = "manifest.json".withCString {
            Darwin.openat(
                lockDescriptor,
                $0,
                O_RDONLY | O_NOFOLLOW | O_CLOEXEC
            )
        }
        guard manifestDescriptor >= 0 else { throw POSIXError.current() }
        defer { _ = Darwin.close(manifestDescriptor) }
        var manifestInfo = stat()
        guard Darwin.fstat(manifestDescriptor, &manifestInfo) == 0,
              (manifestInfo.st_mode & S_IFMT) == S_IFREG,
              manifestInfo.st_size >= 0,
              manifestInfo.st_size <= 1_048_576 else {
            throw POSIXError(.EINVAL)
        }
        return try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: readAll(
                descriptor: manifestDescriptor,
                maximumLength: 1_048_576
            )
        )
    }

    private static func isolateRoot(
        root: URL,
        rootName: String,
        parentDescriptor: Int32,
        expectedIdentity: UpdateFilesystemIdentity,
        observe: (UpdateBootstrapRootRecoveryEvent) throws -> Void
    ) throws -> URL {
        var pathInfo = stat()
        guard rootName.withCString({
            Darwin.fstatat(
                parentDescriptor,
                $0,
                &pathInfo,
                AT_SYMLINK_NOFOLLOW
            )
        }) == 0,
              UpdateFilesystemIdentity(
                device: UInt64(bitPattern: Int64(pathInfo.st_dev)),
                inode: UInt64(pathInfo.st_ino)
              ) == expectedIdentity else {
            throw POSIXError(.ESTALE)
        }
        let recoveryName = "\(rootName).recovery-\(UUID().uuidString)"
        let renameResult = rootName.withCString { source in
            recoveryName.withCString { destination in
                Darwin.renameatx_np(
                    parentDescriptor,
                    source,
                    parentDescriptor,
                    destination,
                    UInt32(RENAME_EXCL)
                )
            }
        }
        guard renameResult == 0,
              Darwin.fsync(parentDescriptor) == 0 else {
            throw POSIXError.current()
        }
        try observe(.afterIsolationBeforeFreshRootCreation)
        guard rootName.withCString({
            Darwin.mkdirat(parentDescriptor, $0, S_IRWXU)
        }) == 0 else {
            let originalCode = errno
            _ = recoveryName.withCString { source in
                rootName.withCString { destination in
                    Darwin.renameatx_np(
                        parentDescriptor,
                        source,
                        parentDescriptor,
                        destination,
                        UInt32(RENAME_EXCL)
                    )
                }
            }
            _ = Darwin.fsync(parentDescriptor)
            throw POSIXError(POSIXErrorCode(rawValue: originalCode) ?? .EIO)
        }
        guard Darwin.fsync(parentDescriptor) == 0 else {
            throw POSIXError.current()
        }
        return root
            .deletingLastPathComponent()
            .appendingPathComponent(recoveryName, isDirectory: true)
    }

    private static func acquireBootstrapGate(
        parentDescriptor: Int32
    ) throws -> Int32 {
        let gateName = ".updates-bootstrap-gate"
        let descriptor = gateName.withCString {
            Darwin.openat(
                parentDescriptor,
                $0,
                O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC,
                S_IRUSR | S_IWUSR
            )
        }
        guard descriptor >= 0 else { throw POSIXError.current() }
        var descriptorInfo = stat()
        var pathInfo = stat()
        let descriptorValid = Darwin.fstat(descriptor, &descriptorInfo) == 0
        let pathValid = gateName.withCString {
            Darwin.fstatat(
                parentDescriptor,
                $0,
                &pathInfo,
                AT_SYMLINK_NOFOLLOW
            )
        } == 0
        guard descriptorValid,
              pathValid,
              (descriptorInfo.st_mode & S_IFMT) == S_IFREG,
              (pathInfo.st_mode & S_IFMT) == S_IFREG,
              descriptorInfo.st_dev == pathInfo.st_dev,
              descriptorInfo.st_ino == pathInfo.st_ino,
              flock(descriptor, LOCK_EX) == 0 else {
            _ = Darwin.close(descriptor)
            throw POSIXError.current()
        }
        return descriptor
    }

    private static func createRootIfMissing(
        named name: String,
        parentDescriptor: Int32
    ) throws {
        let result = name.withCString {
            Darwin.mkdirat(parentDescriptor, $0, S_IRWXU)
        }
        guard result == 0 || errno == EEXIST else {
            throw POSIXError.current()
        }
    }

    private static func openPinnedRoot(
        named name: String,
        parentDescriptor: Int32
    ) throws -> Int32 {
        let descriptor = name.withCString {
            Darwin.openat(
                parentDescriptor,
                $0,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            )
        }
        guard descriptor >= 0 else { throw POSIXError.current() }
        var descriptorInfo = stat()
        var pathInfo = stat()
        let descriptorValid = Darwin.fstat(descriptor, &descriptorInfo) == 0
        let pathValid = name.withCString {
            Darwin.fstatat(
                parentDescriptor,
                $0,
                &pathInfo,
                AT_SYMLINK_NOFOLLOW
            )
        } == 0
        guard descriptorValid,
              pathValid,
              (descriptorInfo.st_mode & S_IFMT) == S_IFDIR,
              (pathInfo.st_mode & S_IFMT) == S_IFDIR,
              descriptorInfo.st_dev == pathInfo.st_dev,
              descriptorInfo.st_ino == pathInfo.st_ino else {
            _ = Darwin.close(descriptor)
            throw POSIXError(.EINVAL)
        }
        return descriptor
    }

    private static func filesystemIdentity(
        for descriptor: Int32
    ) throws -> UpdateFilesystemIdentity {
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0 else {
            throw POSIXError.current()
        }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }

    private static func entryExists(
        named name: String,
        directoryDescriptor: Int32
    ) throws -> Bool {
        var info = stat()
        let result = name.withCString {
            Darwin.fstatat(
                directoryDescriptor,
                $0,
                &info,
                AT_SYMLINK_NOFOLLOW
            )
        }
        if result == 0 { return true }
        guard errno == ENOENT else { throw POSIXError.current() }
        return false
    }

    private static func readMarker(
        from directoryDescriptor: Int32
    ) throws -> UpdateRootSessionMarker? {
        let descriptor = markerName.withCString {
            Darwin.openat(
                directoryDescriptor,
                $0,
                O_RDONLY | O_NOFOLLOW | O_CLOEXEC
            )
        }
        if descriptor < 0 {
            guard errno == ENOENT else { throw POSIXError.current() }
            return nil
        }
        defer { _ = Darwin.close(descriptor) }
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0,
              info.st_size <= 16_384 else {
            throw POSIXError(.EINVAL)
        }
        return try JSONDecoder().decode(
            UpdateRootSessionMarker.self,
            from: readAll(descriptor: descriptor, maximumLength: 16_384)
        )
    }

    private static func writeMarker(
        _ marker: UpdateRootSessionMarker,
        directoryDescriptor: Int32,
        replacing: Bool
    ) throws {
        let temporaryName = "\(markerName).tmp-\(UUID().uuidString)"
        let descriptor = temporaryName.withCString {
            Darwin.openat(
                directoryDescriptor,
                $0,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                S_IRUSR | S_IWUSR
            )
        }
        guard descriptor >= 0 else { throw POSIXError.current() }
        do {
            try writeAll(
                JSONEncoder().encode(marker),
                descriptor: descriptor
            )
            guard Darwin.fsync(descriptor) == 0 else {
                throw POSIXError.current()
            }
        } catch {
            _ = Darwin.close(descriptor)
            _ = temporaryName.withCString {
                Darwin.unlinkat(directoryDescriptor, $0, 0)
            }
            throw error
        }
        _ = Darwin.close(descriptor)

        let renameResult: Int32
        if replacing {
            renameResult = temporaryName.withCString { source in
                markerName.withCString { destination in
                    Darwin.renameat(
                        directoryDescriptor,
                        source,
                        directoryDescriptor,
                        destination
                    )
                }
            }
        } else {
            renameResult = temporaryName.withCString { source in
                markerName.withCString { destination in
                    Darwin.renameatx_np(
                        directoryDescriptor,
                        source,
                        directoryDescriptor,
                        destination,
                        UInt32(RENAME_EXCL)
                    )
                }
            }
        }
        guard renameResult == 0 else {
            let code = errno
            _ = temporaryName.withCString {
                Darwin.unlinkat(directoryDescriptor, $0, 0)
            }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        guard Darwin.fsync(directoryDescriptor) == 0 else {
            throw POSIXError.current()
        }
    }

    private static func readAll(
        descriptor: Int32,
        maximumLength: Int
    ) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count == 0 { return data }
            if count < 0 {
                if errno == EINTR { continue }
                throw POSIXError.current()
            }
            guard data.count + count <= maximumLength else {
                throw POSIXError(.EFBIG)
            }
            data.append(buffer, count: count)
        }
    }

    private static func writeAll(
        _ data: Data,
        descriptor: Int32
    ) throws {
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
                    throw POSIXError.current()
                }
                offset += count
            }
        }
    }
}

enum UpdateStartupMaintenanceOutcome: Equatable, Sendable {
    case skipped
    case ready
    case blocked
}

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

    static func runIfAllowed(
        allowsLaunchMaintenance: Bool,
        environment: [String: String],
        bootstrapDisposition: UpdateBootstrapRootRecoveryDisposition,
        currentVersion: String,
        bundleIdentifier: String?
    ) async -> UpdateStartupMaintenanceOutcome {
        guard shouldSchedule(
            allowsLaunchMaintenance: allowsLaunchMaintenance,
            environment: environment
        ) else {
            return .skipped
        }
        guard bootstrapDisposition != .blocked,
              let current = UpdateProcessIdentity.current() else {
            UpdateDiagnosticsLog.event(
                "startup maintenance blocked: bootstrap disposition \(bootstrapDisposition)"
            )
            return .blocked
        }

        return await Task.detached(priority: .utility) {
            let root = UpdateDirectories.defaultUpdatesDirectory()
            guard let store = try? UpdateArtifactStore(root: root),
                  let coordinator = try? UpdateTransactionCoordinator(
                    root: store.root,
                    ownerIdentity: current,
                    identityChecker: LiveUpdateProcessIdentityChecker()
                  ) else {
                UpdateDiagnosticsLog.install(
                    "startup maintenance blocked: artifact store or coordinator init failed",
                    root: root
                )
                return UpdateStartupMaintenanceOutcome.blocked
            }
            let instanceChecker = LiveUpdateInstanceChecker(
                bundleIdentifier: bundleIdentifier
            )
            guard let recovery = try? await coordinator.recoverAtStartup(
                currentVersion: currentVersion,
                artifactStore: store,
                instanceChecker: instanceChecker
            ) else {
                UpdateDiagnosticsLog.install(
                    "startup maintenance blocked: recoverAtStartup threw",
                    root: root
                )
                return UpdateStartupMaintenanceOutcome.blocked
            }
            switch recovery.disposition {
            case .recovered, .retainedNewerReady:
                break
            case .needsInstallRecovery, .skippedAmbiguous:
                UpdateDiagnosticsLog.install(
                    "startup maintenance blocked: recovery disposition \(recovery.disposition)",
                    root: root
                )
                return UpdateStartupMaintenanceOutcome.blocked
            }
            _ = try? await coordinator.sweepLegacyArtifactsAtStartup(
                instanceChecker: instanceChecker
            )
            return UpdateStartupMaintenanceOutcome.ready
        }.value
    }
}

struct LiveUpdateInstanceChecker: UpdateInstanceChecking {
    let bundleIdentifier: String?

    func status(current: UpdateProcessIdentity) -> UpdateInstanceStatus {
        guard let bundleIdentifier else { return .unknown }
        let applications = NSRunningApplication.runningApplications(
            withBundleIdentifier: bundleIdentifier
        )
        guard !applications.contains(where: {
            $0.processIdentifier != current.pid
        }) else {
            return .otherInstance
        }
        let currentApplication = NSRunningApplication.current
        guard applications.contains(where: {
            $0.processIdentifier == current.pid
        }) || (
            currentApplication.processIdentifier == current.pid
                && currentApplication.bundleIdentifier == bundleIdentifier
        ) else {
            return .unknown
        }
        guard UpdateProcessIdentity.lookup(pid: current.pid) == current else {
            return .unknown
        }
        return .exactlyCurrent(current)
    }
}

private extension POSIXError {
    static func current() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
