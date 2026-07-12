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

enum UpdateArtifactQuarantineResult: Equatable, Sendable {
    case nothingToQuarantine
    case quarantined([UpdateArtifactQuarantineRecord])
}

enum UpdateArtifactPersistedLocation: Equatable, Sendable {
    case original(URL)
    case quarantine(URL)
}

struct UpdateOwnedDirectoryComponent: Equatable, Sendable {
    let name: String
    let device: UInt64
    let inode: UInt64
}

struct UpdateOwnedDirectoryBinding: Equatable, Sendable {
    let components: [UpdateOwnedDirectoryComponent]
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
    }

    var observe: (Event) throws -> Void = { _ in }
    var openPath: (String, Int32) throws -> Int32
    var openAt: (Int32, String, Int32) throws -> Int32
    var close: (Int32) -> Void
    var mkdirAt: (Int32, String, mode_t) throws -> Void
    var statAt: (Int32, String, Int32) throws -> stat
    var statFileDescriptor: (Int32) throws -> stat
    var renameAtExclusive: (Int32, String, Int32, String) throws -> Void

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
            }
        )
    }
}

final class UpdateArtifactStore {
    private struct FileIdentity: Equatable {
        let device: UInt64
        let inode: UInt64

        init(_ info: stat) {
            device = UInt64(bitPattern: Int64(info.st_dev))
            inode = UInt64(info.st_ino)
        }

        init(_ record: UpdateArtifactQuarantineRecord) {
            device = record.device
            inode = record.inode
        }
    }

    private enum Location: Equatable {
        case original
        case quarantine(String)
    }

    private enum IdentityStatus: Equatable {
        case missing
        case matching
        case mismatch
    }

    private struct Ownership {
        let originalName: String
        let identity: FileIdentity
        var location: Location
    }

    let root: URL
    let rootIdentity: UpdateFilesystemIdentity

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
            let rootInfo = try systemCalls.statFileDescriptor(rootDescriptor)
            guard Self.isDirectory(rootInfo) else {
                throw UpdateArtifactStoreError.invalidRoot(root)
            }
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

            self.rootIdentity = UpdateFilesystemIdentity(
                device: UInt64(bitPattern: Int64(rootInfo.st_dev)),
                inode: UInt64(rootInfo.st_ino)
            )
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

    func isRootPathCurrent() -> Bool {
        let descriptor: Int32
        do {
            descriptor = try systemCalls.openPath(
                root.path,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            )
        } catch {
            return false
        }
        defer { systemCalls.close(descriptor) }

        do {
            let info = try systemCalls.statFileDescriptor(descriptor)
            guard Self.isDirectory(info) else { return false }
            return rootIdentity == UpdateFilesystemIdentity(
                device: UInt64(bitPattern: Int64(info.st_dev)),
                inode: UInt64(info.st_ino)
            )
        } catch {
            return false
        }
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

    func createOwnedDirectory(
        named component: String,
        under record: UpdateArtifactQuarantineRecord
    ) throws -> UpdateOwnedDirectoryBinding {
        guard Self.isStrictRelativeComponent(component) else {
            throw UpdateArtifactStoreError.invalidArtifact(originalURL(component))
        }
        return try withOriginalArtifactDescriptor(record) { descriptor, artifactURL in
            let directoryURL = artifactURL.appendingPathComponent(component, isDirectory: true)
            do {
                try systemCalls.mkdirAt(descriptor, component, S_IRWXU)
                let opened = try openVerifiedDirectory(
                    named: component,
                    relativeTo: descriptor,
                    at: directoryURL
                )
                defer { systemCalls.close(opened.descriptor) }
                return UpdateOwnedDirectoryBinding(components: [
                    UpdateOwnedDirectoryComponent(
                        name: component,
                        device: opened.identity.device,
                        inode: opened.identity.inode
                    )
                ])
            } catch {
                throw Self.storeError(error, at: directoryURL)
            }
        }
    }

    func bindOwnedDirectory(
        named component: String,
        under record: UpdateArtifactQuarantineRecord
    ) throws -> UpdateOwnedDirectoryBinding {
        try bindOwnedDirectory(
            named: component,
            under: UpdateOwnedDirectoryBinding(components: []),
            ownedBy: record
        )
    }

    func bindOwnedDirectory(
        named component: String,
        under parent: UpdateOwnedDirectoryBinding,
        ownedBy record: UpdateArtifactQuarantineRecord
    ) throws -> UpdateOwnedDirectoryBinding {
        guard Self.isStrictRelativeComponent(component),
              parent.components.allSatisfy({ Self.isStrictRelativeComponent($0.name) }) else {
            throw UpdateArtifactStoreError.invalidArtifact(originalURL(component))
        }
        return try withOriginalArtifactDescriptor(record) { descriptor, artifactURL in
            var openedDescriptors: [Int32] = []
            defer { openedDescriptors.reversed().forEach(systemCalls.close) }
            var currentDescriptor = descriptor
            var currentURL = artifactURL

            for expected in parent.components {
                currentURL.appendPathComponent(expected.name, isDirectory: true)
                let opened = try openVerifiedDirectory(
                    named: expected.name,
                    relativeTo: currentDescriptor,
                    at: currentURL
                )
                guard opened.identity.device == expected.device,
                      opened.identity.inode == expected.inode else {
                    systemCalls.close(opened.descriptor)
                    throw UpdateArtifactStoreError.invalidArtifact(currentURL)
                }
                openedDescriptors.append(opened.descriptor)
                currentDescriptor = opened.descriptor
            }

            currentURL.appendPathComponent(component, isDirectory: true)
            let child = try openVerifiedDirectory(
                named: component,
                relativeTo: currentDescriptor,
                at: currentURL
            )
            defer { systemCalls.close(child.descriptor) }
            return UpdateOwnedDirectoryBinding(components: parent.components + [
                UpdateOwnedDirectoryComponent(
                    name: component,
                    device: child.identity.device,
                    inode: child.identity.inode
                )
            ])
        }
    }

    func validateOwnedDirectory(
        _ binding: UpdateOwnedDirectoryBinding,
        ownedBy record: UpdateArtifactQuarantineRecord
    ) -> Bool {
        guard !binding.components.isEmpty,
              binding.components.allSatisfy({ Self.isStrictRelativeComponent($0.name) }) else {
            return false
        }
        do {
            return try withOriginalArtifactDescriptor(record) { descriptor, artifactURL in
                var openedDescriptors: [Int32] = []
                defer { openedDescriptors.reversed().forEach(systemCalls.close) }
                var currentDescriptor = descriptor
                var currentURL = artifactURL

                for expected in binding.components {
                    currentURL.appendPathComponent(expected.name, isDirectory: true)
                    let opened = try openVerifiedDirectory(
                        named: expected.name,
                        relativeTo: currentDescriptor,
                        at: currentURL
                    )
                    guard opened.identity.device == expected.device,
                          opened.identity.inode == expected.inode else {
                        systemCalls.close(opened.descriptor)
                        return false
                    }
                    openedDescriptors.append(opened.descriptor)
                    currentDescriptor = opened.descriptor
                }
                return true
            }
        } catch {
            return false
        }
    }

    func prepareQuarantineOwnedArtifacts(
        _ urls: [URL]
    ) throws -> [UpdateArtifactQuarantineRecord] {
        try ownershipLock.withLock {
            let names = try prevalidatedArtifactNames(urls)
            var plannedQuarantineNames: Set<String> = []
            return try names.map { name in
                guard let owned = ownership[name] else {
                    throw UpdateArtifactStoreError.unownedArtifact(originalURL(name))
                }
                let quarantineName: String
                switch owned.location {
                case .original:
                    quarantineName = try unusedQuarantineName(
                        excluding: plannedQuarantineNames
                    )
                case .quarantine(let existing):
                    quarantineName = existing
                }
                guard plannedQuarantineNames.insert(quarantineName).inserted else {
                    throw UpdateArtifactStoreError.duplicateArtifact(
                        quarantineURL(quarantineName)
                    )
                }
                return try UpdateArtifactQuarantineRecord(
                    originalRelativeName: name,
                    quarantineRelativeName: quarantineName,
                    device: owned.identity.device,
                    inode: owned.identity.inode
                )
            }
        }
    }

    func locatePersistedArtifact(
        _ record: UpdateArtifactQuarantineRecord
    ) throws -> UpdateArtifactPersistedLocation {
        let expected = FileIdentity(record)
        let originalStatus = try entryIdentityStatus(
            directory: rootDescriptor,
            name: record.originalRelativeName,
            expected: expected
        )
        let quarantineStatus = try entryIdentityStatus(
            directory: trashDescriptor,
            name: record.quarantineRelativeName,
            expected: expected
        )
        switch (originalStatus, quarantineStatus) {
        case (.matching, .missing):
            return .original(originalURL(record.originalRelativeName))
        case (.missing, .matching):
            return .quarantine(quarantineURL(record.quarantineRelativeName))
        default:
            throw UpdateArtifactStoreError.invalidArtifact(
                quarantineURL(record.quarantineRelativeName)
            )
        }
    }

    func quarantineOwnedArtifacts(
        _ records: [UpdateArtifactQuarantineRecord]
    ) throws -> UpdateArtifactQuarantineResult {
        try ownershipLock.withLock {
            guard !records.isEmpty else { return .nothingToQuarantine }
            try bindPersistedRecords(records)
            var movedThisAttempt: [String] = []

            do {
                for persisted in records {
                    let name = persisted.originalRelativeName
                    guard let owned = ownership[name] else {
                        throw UpdateArtifactStoreError.unownedArtifact(originalURL(name))
                    }
                    guard owned.location == .original else { continue }
                    try moveToQuarantine(persisted)
                    movedThisAttempt.append(name)
                }
            } catch {
                guard rollback(movedThisAttempt) else {
                    throw UpdateArtifactStoreError.rollbackFailed(root.appendingPathComponent(".Trash"))
                }
                throw error
            }

            return .quarantined(records)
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

    private func bindPersistedRecords(
        _ records: [UpdateArtifactQuarantineRecord]
    ) throws {
        var originalNames: Set<String> = []
        var quarantineNames: Set<String> = []
        let locations = try records.map { record -> UpdateArtifactPersistedLocation in
            guard originalNames.insert(record.originalRelativeName).inserted else {
                throw UpdateArtifactStoreError.duplicateArtifact(
                    originalURL(record.originalRelativeName)
                )
            }
            guard quarantineNames.insert(record.quarantineRelativeName).inserted else {
                throw UpdateArtifactStoreError.duplicateArtifact(
                    quarantineURL(record.quarantineRelativeName)
                )
            }
            return try locatePersistedArtifact(record)
        }

        var additions: [String: Ownership] = [:]
        for (record, persistedLocation) in zip(records, locations) {
            let identity = FileIdentity(record)
            let location: Location
            switch persistedLocation {
            case .original:
                location = .original
            case .quarantine:
                location = .quarantine(record.quarantineRelativeName)
            }
            if let existing = ownership[record.originalRelativeName] {
                guard existing.originalName == record.originalRelativeName,
                      existing.identity == identity,
                      existing.location == location else {
                    throw UpdateArtifactStoreError.invalidArtifact(
                        originalURL(record.originalRelativeName)
                    )
                }
            } else {
                additions[record.originalRelativeName] = Ownership(
                    originalName: record.originalRelativeName,
                    identity: identity,
                    location: location
                )
            }
        }
        for (name, owned) in additions {
            ownership[name] = owned
        }
    }

    private func unusedQuarantineName(excluding planned: Set<String>) throws -> String {
        for _ in 0..<8 {
            let candidate = UUID().uuidString
            guard !planned.contains(candidate) else { continue }
            do {
                _ = try systemCalls.statAt(
                    trashDescriptor,
                    candidate,
                    AT_SYMLINK_NOFOLLOW
                )
            } catch {
                if Self.posixCode(error) == ENOENT { return candidate }
                throw error
            }
        }
        throw UpdateArtifactStoreError.fileOperationFailed(
            root.appendingPathComponent(".Trash"),
            EEXIST
        )
    }

    private func moveToQuarantine(_ persisted: UpdateArtifactQuarantineRecord) throws {
        let name = persisted.originalRelativeName
        guard let record = ownership[name],
              record.identity == FileIdentity(persisted),
              record.location == .original else {
            throw UpdateArtifactStoreError.unownedArtifact(originalURL(name))
        }
        let sourceURL = originalURL(name)
        let quarantine = persisted.quarantineRelativeName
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
                quarantineURL(quarantine)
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

    private func entryIdentity(
        directory: Int32,
        name: String,
        expected: FileIdentity
    ) throws -> Bool {
        try entryIdentityStatus(
            directory: directory,
            name: name,
            expected: expected
        ) == .matching
    }

    private func withOriginalArtifactDescriptor<T>(
        _ record: UpdateArtifactQuarantineRecord,
        _ body: (Int32, URL) throws -> T
    ) throws -> T {
        guard case .original(let artifactURL) = try locatePersistedArtifact(record) else {
            throw UpdateArtifactStoreError.invalidArtifact(
                originalURL(record.originalRelativeName)
            )
        }
        let expected = FileIdentity(record)
        let pathInfo = try systemCalls.statAt(
            rootDescriptor,
            record.originalRelativeName,
            AT_SYMLINK_NOFOLLOW
        )
        guard Self.isDirectory(pathInfo), FileIdentity(pathInfo) == expected else {
            throw UpdateArtifactStoreError.invalidArtifact(artifactURL)
        }
        let descriptor = try systemCalls.openAt(
            rootDescriptor,
            record.originalRelativeName,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        defer { systemCalls.close(descriptor) }
        let descriptorInfo = try systemCalls.statFileDescriptor(descriptor)
        guard Self.isDirectory(descriptorInfo),
              FileIdentity(descriptorInfo) == expected,
              FileIdentity(descriptorInfo) == FileIdentity(pathInfo) else {
            throw UpdateArtifactStoreError.invalidArtifact(artifactURL)
        }
        return try body(descriptor, artifactURL)
    }

    private func openVerifiedDirectory(
        named component: String,
        relativeTo parentDescriptor: Int32,
        at url: URL
    ) throws -> (descriptor: Int32, identity: FileIdentity) {
        let pathInfo = try systemCalls.statAt(
            parentDescriptor,
            component,
            AT_SYMLINK_NOFOLLOW
        )
        guard Self.isDirectory(pathInfo) else {
            throw UpdateArtifactStoreError.invalidArtifact(url)
        }
        let descriptor = try systemCalls.openAt(
            parentDescriptor,
            component,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        do {
            let descriptorInfo = try systemCalls.statFileDescriptor(descriptor)
            guard Self.isDirectory(descriptorInfo),
                  FileIdentity(descriptorInfo) == FileIdentity(pathInfo) else {
                throw UpdateArtifactStoreError.invalidArtifact(url)
            }
            return (descriptor, FileIdentity(descriptorInfo))
        } catch {
            systemCalls.close(descriptor)
            throw error
        }
    }

    private func entryIdentityStatus(
        directory: Int32,
        name: String,
        expected: FileIdentity
    ) throws -> IdentityStatus {
        do {
            let info = try systemCalls.statAt(directory, name, AT_SYMLINK_NOFOLLOW)
            guard Self.isDirectory(info), FileIdentity(info) == expected else {
                return .mismatch
            }
            let descriptor = try systemCalls.openAt(
                directory,
                name,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            )
            defer { systemCalls.close(descriptor) }
            let descriptorInfo = try systemCalls.statFileDescriptor(descriptor)
            return Self.isDirectory(descriptorInfo)
                && FileIdentity(descriptorInfo) == expected
                && FileIdentity(descriptorInfo) == FileIdentity(info)
                ? .matching
                : .mismatch
        } catch {
            if Self.posixCode(error) == ENOENT { return .missing }
            throw error
        }
    }

    private func originalURL(_ name: String) -> URL {
        root.appendingPathComponent(name, isDirectory: true)
    }

    private func quarantineURL(_ name: String) -> URL {
        root.appendingPathComponent(".Trash", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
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

    private static func isStrictRelativeComponent(_ component: String) -> Bool {
        !component.isEmpty
            && component != "."
            && component != ".."
            && !component.contains("/")
            && !component.contains("\0")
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
