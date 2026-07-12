import Darwin
import Foundation

enum UpdateArtifactStoreError: Error {
    case invalidRoot(URL)
    case invalidArtifact(URL)
    case unownedArtifact(URL)
    case duplicateArtifact(URL)
    case fileOperationFailed(URL, Int32)
    case rollbackFailed(URL)
}

enum UpdateArtifactCleanupResult: Equatable {
    case nothingToRemove
    case quarantinedForRetry([URL])
}

private struct UpdateArtifactPOSIXError: Error {
    let code: Int32
}

struct UpdateArtifactStoreSystemCalls {
    enum Event: Equatable {
        case beforeAllocate(String)
        case beforeForwardRename(String)
        case afterForwardRename(String, quarantine: String)
        case beforeRollbackRename(String, quarantine: String)
        case beforeQuarantineDelete(String, quarantine: String)
    }

    var observe: (Event) throws -> Void = { _ in }
    var openPath: (String, Int32) throws -> Int32
    var openAt: (Int32, String, Int32) throws -> Int32
    var close: (Int32) -> Void
    var mkdirAt: (Int32, String, mode_t) throws -> Void
    var statAt: (Int32, String, Int32) throws -> stat
    var statFileDescriptor: (Int32) throws -> stat
    var truncateFileDescriptor: (Int32) throws -> Void
    var renameAtExclusive: (Int32, String, Int32, String) throws -> Void
    var unlinkAt: (Int32, String, Int32) throws -> Void
    var directoryEntries: (Int32) throws -> [String]

    static var live: UpdateArtifactStoreSystemCalls {
        UpdateArtifactStoreSystemCalls(
            openPath: { path, flags in
                let descriptor = path.withCString { Darwin.open($0, flags) }
                guard descriptor >= 0 else { throw UpdateArtifactPOSIXError(code: errno) }
                return descriptor
            },
            openAt: { directory, name, flags in
                let descriptor = name.withCString { Darwin.openat(directory, $0, flags) }
                guard descriptor >= 0 else { throw UpdateArtifactPOSIXError(code: errno) }
                return descriptor
            },
            close: { descriptor in
                _ = Darwin.close(descriptor)
            },
            mkdirAt: { directory, name, mode in
                guard name.withCString({ Darwin.mkdirat(directory, $0, mode) }) == 0 else {
                    throw UpdateArtifactPOSIXError(code: errno)
                }
            },
            statAt: { directory, name, flags in
                var result = stat()
                guard name.withCString({ Darwin.fstatat(directory, $0, &result, flags) }) == 0 else {
                    throw UpdateArtifactPOSIXError(code: errno)
                }
                return result
            },
            statFileDescriptor: { descriptor in
                var result = stat()
                guard Darwin.fstat(descriptor, &result) == 0 else {
                    throw UpdateArtifactPOSIXError(code: errno)
                }
                return result
            },
            truncateFileDescriptor: { descriptor in
                guard Darwin.ftruncate(descriptor, 0) == 0 else {
                    throw UpdateArtifactPOSIXError(code: errno)
                }
            },
            renameAtExclusive: { sourceDirectory, source, destinationDirectory, destination in
                let result = source.withCString { sourceName in
                    destination.withCString { destinationName in
                        Darwin.renameatx_np(
                            sourceDirectory,
                            sourceName,
                            destinationDirectory,
                            destinationName,
                            UInt32(RENAME_EXCL)
                        )
                    }
                }
                guard result == 0 else { throw UpdateArtifactPOSIXError(code: errno) }
            },
            unlinkAt: { directory, name, flags in
                guard name.withCString({ Darwin.unlinkat(directory, $0, flags) }) == 0 else {
                    throw UpdateArtifactPOSIXError(code: errno)
                }
            },
            directoryEntries: { descriptor in
                let duplicate = Darwin.dup(descriptor)
                guard duplicate >= 0 else { throw UpdateArtifactPOSIXError(code: errno) }
                guard let stream = Darwin.fdopendir(duplicate) else {
                    let code = errno
                    _ = Darwin.close(duplicate)
                    throw UpdateArtifactPOSIXError(code: code)
                }
                defer { Darwin.closedir(stream) }

                var names: [String] = []
                errno = 0
                while let entry = Darwin.readdir(stream) {
                    let name = withUnsafePointer(to: entry.pointee.d_name) { pointer in
                        pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                            String(cString: $0)
                        }
                    }
                    if name != "." && name != ".." {
                        names.append(name)
                    }
                    errno = 0
                }
                guard errno == 0 else { throw UpdateArtifactPOSIXError(code: errno) }
                return names
            }
        )
    }
}

final class UpdateArtifactStore {
    private struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }
    }

    private enum Location: Equatable {
        case original
        case quarantine(String)
    }

    private struct Ownership {
        let originalName: String
        let identity: FileIdentity
        var location: Location
    }

    let root: URL

    private let systemCalls: UpdateArtifactStoreSystemCalls
    private let rootDescriptor: Int32
    private let trashDescriptor: Int32
    private let ownershipLock = NSLock()
    private var ownership: [String: Ownership] = [:]

    init(
        root suppliedRoot: URL,
        systemCalls: UpdateArtifactStoreSystemCalls = .live
    ) throws {
        let root = suppliedRoot.standardizedFileURL
        guard root.isFileURL, root.path.hasPrefix("/"), root.path != "/" else {
            throw UpdateArtifactStoreError.invalidRoot(root)
        }

        self.root = root
        self.systemCalls = systemCalls

        let rootDescriptor: Int32
        do {
            rootDescriptor = try Self.openOrCreateDirectory(
                at: root,
                systemCalls: systemCalls
            )
        } catch {
            throw Self.storeError(error, at: root, fallback: .invalidRoot(root))
        }

        do {
            do {
                try systemCalls.mkdirAt(rootDescriptor, ".Trash", S_IRWXU)
            } catch let error as UpdateArtifactPOSIXError where error.code == EEXIST {
                // Existing is accepted only after the no-follow type and descriptor checks below.
            }

            let pathInfo = try systemCalls.statAt(rootDescriptor, ".Trash", AT_SYMLINK_NOFOLLOW)
            guard Self.isDirectory(pathInfo) else {
                throw UpdateArtifactStoreError.invalidRoot(root.appendingPathComponent(".Trash"))
            }
            let trashDescriptor = try systemCalls.openAt(
                rootDescriptor,
                ".Trash",
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            )
            do {
                let descriptorInfo = try systemCalls.statFileDescriptor(trashDescriptor)
                guard Self.isDirectory(descriptorInfo),
                      FileIdentity(pathInfo) == FileIdentity(descriptorInfo) else {
                    throw UpdateArtifactStoreError.invalidRoot(root.appendingPathComponent(".Trash"))
                }
            } catch {
                systemCalls.close(trashDescriptor)
                throw error
            }

            self.rootDescriptor = rootDescriptor
            self.trashDescriptor = trashDescriptor
        } catch {
            systemCalls.close(rootDescriptor)
            throw Self.storeError(
                error,
                at: root.appendingPathComponent(".Trash"),
                fallback: .invalidRoot(root.appendingPathComponent(".Trash"))
            )
        }
    }

    deinit {
        systemCalls.close(trashDescriptor)
        systemCalls.close(rootDescriptor)
    }

    func contains(_ url: URL) -> Bool {
        let candidate = url.standardizedFileURL
        guard url.isFileURL, url.path == candidate.path else { return false }
        let rootComponents = root.pathComponents
        let candidateComponents = candidate.pathComponents
        guard candidateComponents.count > rootComponents.count,
              candidateComponents.starts(with: rootComponents) else {
            return false
        }

        let relativeComponents = candidateComponents.dropFirst(rootComponents.count)
        var currentDescriptor = rootDescriptor
        var openedDescriptors: [Int32] = []
        defer {
            for descriptor in openedDescriptors.reversed() {
                systemCalls.close(descriptor)
            }
        }

        for (index, component) in relativeComponents.enumerated() {
            let info: stat
            do {
                info = try systemCalls.statAt(
                    currentDescriptor,
                    component,
                    AT_SYMLINK_NOFOLLOW
                )
            } catch {
                return Self.posixCode(error) == ENOENT
            }
            guard !Self.isSymbolicLink(info) else { return false }
            if index == relativeComponents.count - 1 { return true }
            guard Self.isDirectory(info) else { return false }

            let next: Int32
            do {
                next = try systemCalls.openAt(
                    currentDescriptor,
                    component,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
                )
            } catch {
                return false
            }
            do {
                let openedInfo = try systemCalls.statFileDescriptor(next)
                guard Self.isDirectory(openedInfo),
                      FileIdentity(openedInfo) == FileIdentity(info) else {
                    systemCalls.close(next)
                    return false
                }
                openedDescriptors.append(next)
                currentDescriptor = next
            } catch {
                systemCalls.close(next)
                return false
            }
        }
        return false
    }

    func allocate(transactionID: UUID) throws -> URL {
        try ownershipLock.withLock {
            let name = transactionID.uuidString
            let artifactURL = root.appendingPathComponent(name, isDirectory: true)

            if let existing = ownership[name] {
                guard existing.location == .original,
                      try entryIdentity(
                        directory: rootDescriptor,
                        name: name,
                        expected: existing.identity
                      ) else {
                    throw UpdateArtifactStoreError.invalidArtifact(artifactURL)
                }
                return artifactURL
            }

            try systemCalls.observe(.beforeAllocate(name))
            do {
                try systemCalls.mkdirAt(rootDescriptor, name, S_IRWXU)
            } catch let error as UpdateArtifactPOSIXError where error.code == EEXIST {
                throw UpdateArtifactStoreError.unownedArtifact(artifactURL)
            } catch {
                throw Self.storeError(error, at: artifactURL)
            }

            do {
                let descriptor = try systemCalls.openAt(
                    rootDescriptor,
                    name,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
                )
                defer { systemCalls.close(descriptor) }
                let descriptorInfo = try systemCalls.statFileDescriptor(descriptor)
                let pathInfo = try systemCalls.statAt(rootDescriptor, name, AT_SYMLINK_NOFOLLOW)
                guard Self.isDirectory(pathInfo), Self.isDirectory(descriptorInfo),
                      FileIdentity(pathInfo) == FileIdentity(descriptorInfo) else {
                    throw UpdateArtifactStoreError.invalidArtifact(artifactURL)
                }
                ownership[name] = Ownership(
                    originalName: name,
                    identity: FileIdentity(descriptorInfo),
                    location: .original
                )
                return artifactURL
            } catch {
                // The name was created by this call but ownership could not be proven. Do not
                // recursively remove an ambiguous entry; fail safe and leave it for recovery.
                throw Self.storeError(error, at: artifactURL)
            }
        }
    }

    @discardableResult
    func removeOwnedArtifacts(_ urls: [URL]) throws -> UpdateArtifactCleanupResult {
        try ownershipLock.withLock {
            guard !urls.isEmpty else { return .nothingToRemove }
            let names = try prevalidatedArtifactNames(urls)
            var movedThisAttempt: [String] = []

            do {
                for name in names {
                    guard let record = ownership[name] else {
                        throw UpdateArtifactStoreError.unownedArtifact(originalURL(name))
                    }
                    guard record.location == .original else { continue }
                    try moveToQuarantine(name)
                    movedThisAttempt.append(name)
                }
            } catch {
                guard rollback(movedThisAttempt) else {
                    throw UpdateArtifactStoreError.rollbackFailed(root.appendingPathComponent(".Trash"))
                }
                throw error
            }

            for name in names {
                guard let record = ownership[name] else { continue }
                switch record.location {
                case .quarantine(let quarantine):
                    try cleanQuarantineContents(name, quarantine: quarantine)
                case .original:
                    throw UpdateArtifactStoreError.invalidArtifact(originalURL(name))
                }
            }
            return .quarantinedForRetry(names.map(originalURL))
        }
    }

    private func prevalidatedArtifactNames(_ urls: [URL]) throws -> [String] {
        var seen: Set<String> = []
        return try urls.map { supplied in
            guard supplied.isFileURL,
                  supplied.path == supplied.standardizedFileURL.path,
                  supplied.deletingLastPathComponent().path == root.path,
                  UUID(uuidString: supplied.lastPathComponent) != nil else {
                throw UpdateArtifactStoreError.invalidArtifact(supplied)
            }
            let name = supplied.lastPathComponent
            guard seen.insert(name).inserted else {
                throw UpdateArtifactStoreError.duplicateArtifact(supplied)
            }
            guard let record = ownership[name] else {
                throw UpdateArtifactStoreError.unownedArtifact(supplied)
            }
            switch record.location {
            case .original:
                guard try entryIdentity(
                    directory: rootDescriptor,
                    name: name,
                    expected: record.identity
                ) else {
                    throw UpdateArtifactStoreError.invalidArtifact(supplied)
                }
            case .quarantine(let quarantine):
                guard try entryIdentity(
                    directory: trashDescriptor,
                    name: quarantine,
                    expected: record.identity
                ) else {
                    throw UpdateArtifactStoreError.invalidArtifact(supplied)
                }
            }
            return name
        }
    }

    private func moveToQuarantine(_ name: String) throws {
        guard let record = ownership[name], record.location == .original else { return }
        let sourceURL = originalURL(name)
        let quarantine = UUID().uuidString
        try systemCalls.observe(.beforeForwardRename(name))
        guard try entryIdentity(
            directory: rootDescriptor,
            name: name,
            expected: record.identity
        ) else {
            throw UpdateArtifactStoreError.invalidArtifact(sourceURL)
        }

        do {
            try systemCalls.renameAtExclusive(rootDescriptor, name, trashDescriptor, quarantine)
        } catch {
            throw Self.storeError(error, at: sourceURL)
        }
        ownership[name]?.location = .quarantine(quarantine)

        try systemCalls.observe(.afterForwardRename(name, quarantine: quarantine))
        guard try entryIdentity(
            directory: trashDescriptor,
            name: quarantine,
            expected: record.identity
        ) else {
            throw UpdateArtifactStoreError.invalidArtifact(
                root.appendingPathComponent(".Trash/(quarantine)")
            )
        }
    }

    private func rollback(_ names: [String]) -> Bool {
        var restoredAll = true
        for name in names.reversed() {
            guard let record = ownership[name],
                  case .quarantine(let quarantine) = record.location else {
                continue
            }
            do {
                try systemCalls.observe(.beforeRollbackRename(name, quarantine: quarantine))
                guard try entryIdentity(
                    directory: trashDescriptor,
                    name: quarantine,
                    expected: record.identity
                ) else {
                    restoredAll = false
                    continue
                }
                try systemCalls.renameAtExclusive(trashDescriptor, quarantine, rootDescriptor, name)
                ownership[name]?.location = .original
                guard try entryIdentity(
                    directory: rootDescriptor,
                    name: name,
                    expected: record.identity
                ) else {
                    restoredAll = false
                    continue
                }
            } catch {
                restoredAll = false
            }
        }
        return restoredAll
    }

    private func cleanQuarantineContents(_ originalName: String, quarantine: String) throws {
        guard let record = ownership[originalName],
              record.location == .quarantine(quarantine) else {
            throw UpdateArtifactStoreError.unownedArtifact(originalURL(originalName))
        }
        try systemCalls.observe(
            .beforeQuarantineDelete(originalName, quarantine: quarantine)
        )

        let descriptor: Int32
        do {
            descriptor = try systemCalls.openAt(
                trashDescriptor,
                quarantine,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            )
        } catch {
            throw Self.storeError(error, at: originalURL(originalName))
        }
        defer { systemCalls.close(descriptor) }

        do {
            let info = try systemCalls.statFileDescriptor(descriptor)
            guard Self.isDirectory(info), FileIdentity(info) == record.identity else {
                throw UpdateArtifactStoreError.invalidArtifact(originalURL(originalName))
            }
            try recursivelyDeleteContents(of: descriptor)
            guard try entryIdentity(
                directory: trashDescriptor,
                name: quarantine,
                expected: record.identity
            ) else {
                throw UpdateArtifactStoreError.invalidArtifact(originalURL(originalName))
            }
        } catch {
            throw Self.storeError(error, at: originalURL(originalName))
        }
    }

    private func recursivelyDeleteContents(of directory: Int32) throws {
        for name in try systemCalls.directoryEntries(directory) {
            let info = try systemCalls.statAt(directory, name, AT_SYMLINK_NOFOLLOW)
            if Self.isDirectory(info) {
                let child = try systemCalls.openAt(
                    directory,
                    name,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
                )
                do {
                    let openedInfo = try systemCalls.statFileDescriptor(child)
                    guard Self.isDirectory(openedInfo),
                          FileIdentity(openedInfo) == FileIdentity(info) else {
                        throw UpdateArtifactStoreError.invalidArtifact(originalURL(name))
                    }
                    try recursivelyDeleteContents(of: child)
                    let currentInfo = try systemCalls.statAt(directory, name, AT_SYMLINK_NOFOLLOW)
                    guard Self.isDirectory(currentInfo),
                          FileIdentity(currentInfo) == FileIdentity(openedInfo) else {
                        throw UpdateArtifactStoreError.invalidArtifact(originalURL(name))
                    }
                } catch {
                    systemCalls.close(child)
                    throw error
                }
                systemCalls.close(child)
            } else {
                guard Self.isRegularFile(info) else {
                    // Symlinks and special entries are retained. There is no macOS primitive
                    // that atomically binds unlinkat to the identity observed by fstatat.
                    continue
                }
                let file = try systemCalls.openAt(
                    directory,
                    name,
                    O_WRONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC
                )
                do {
                    let openedInfo = try systemCalls.statFileDescriptor(file)
                    guard Self.isRegularFile(openedInfo),
                          FileIdentity(openedInfo) == FileIdentity(info) else {
                        throw UpdateArtifactStoreError.invalidArtifact(originalURL(name))
                    }
                    try systemCalls.truncateFileDescriptor(file)
                    let currentInfo = try systemCalls.statAt(
                        directory,
                        name,
                        AT_SYMLINK_NOFOLLOW
                    )
                    guard Self.isRegularFile(currentInfo),
                          FileIdentity(currentInfo) == FileIdentity(openedInfo) else {
                        throw UpdateArtifactStoreError.invalidArtifact(originalURL(name))
                    }
                } catch {
                    systemCalls.close(file)
                    throw error
                }
                systemCalls.close(file)
            }
        }
    }

    private func entryIdentity(
        directory: Int32,
        name: String,
        expected: FileIdentity
    ) throws -> Bool {
        do {
            let info = try systemCalls.statAt(directory, name, AT_SYMLINK_NOFOLLOW)
            return Self.isDirectory(info) && FileIdentity(info) == expected
        } catch {
            if Self.posixCode(error) == ENOENT { return false }
            throw error
        }
    }

    private func originalURL(_ name: String) -> URL {
        root.appendingPathComponent(name, isDirectory: true)
    }

    private static func openOrCreateDirectory(
        at root: URL,
        systemCalls: UpdateArtifactStoreSystemCalls
    ) throws -> Int32 {
        let parent = root.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parent,
            withIntermediateDirectories: true
        )
        let parentDescriptor = try systemCalls.openPath(
            parent.path,
            O_RDONLY | O_DIRECTORY | O_CLOEXEC
        )
        let name = root.lastPathComponent
        defer { systemCalls.close(parentDescriptor) }

        do {
            try systemCalls.mkdirAt(parentDescriptor, name, S_IRWXU)
        } catch let error as UpdateArtifactPOSIXError where error.code == EEXIST {
            // Existing root is accepted only after no-follow stat/open verification.
        }
        let pathInfo = try systemCalls.statAt(parentDescriptor, name, AT_SYMLINK_NOFOLLOW)
        guard isDirectory(pathInfo) else {
            throw UpdateArtifactStoreError.invalidRoot(root)
        }
        let rootDescriptor = try systemCalls.openAt(
            parentDescriptor,
            name,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        do {
            let descriptorInfo = try systemCalls.statFileDescriptor(rootDescriptor)
            guard isDirectory(descriptorInfo),
                  FileIdentity(pathInfo) == FileIdentity(descriptorInfo) else {
                throw UpdateArtifactStoreError.invalidRoot(root)
            }
        } catch {
            systemCalls.close(rootDescriptor)
            throw error
        }
        return rootDescriptor
    }

    private static func isDirectory(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFDIR
    }

    private static func isSymbolicLink(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFLNK
    }

    private static func isRegularFile(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG
    }

    private static func posixCode(_ error: Error) -> Int32? {
        if let error = error as? UpdateArtifactPOSIXError { return error.code }
        if let error = error as? POSIXError { return error.code.rawValue }
        return nil
    }

    private static func storeError(
        _ error: Error,
        at url: URL,
        fallback: UpdateArtifactStoreError? = nil
    ) -> Error {
        if error is UpdateArtifactStoreError { return error }
        if let code = posixCode(error) {
            return UpdateArtifactStoreError.fileOperationFailed(url, code)
        }
        return fallback ?? error
    }
}
