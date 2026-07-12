import Darwin
import Foundation

enum LegacyUpdateSweepDisposition: Equatable, Sendable {
    case completed
    case alreadyCompleted
    case skippedAmbiguous
}

struct LegacyUpdateSweepReport: Equatable, Sendable {
    let disposition: LegacyUpdateSweepDisposition
    let finalizedObjects: Int
    let permanentlyRetainedAmbiguousEntries: Int
}

enum LegacyUpdateSweepEvent: Equatable, Sendable {
    case intentPersisted(UUID)
    case renameCompletedBeforeMovedPublication(UUID)
    case deleteCompletedBeforeSourceRemoval(UUID)
    case recordsClearedBeforeMarker
}

struct LegacyUpdateSweepRecord: Codable, Equatable {
    enum Parent: String, Codable { case downloads = "Downloads", staging = "Staging" }
    let id: UUID
    let parent: Parent
    let originalName: String
    let quarantineName: String
    let identity: UpdateFilesystemIdentity
    let isDirectory: Bool
    var moved: Bool
}

struct LegacyUpdateSweepJournal: Codable, Equatable {
    var complete: Bool
    var records: [LegacyUpdateSweepRecord]
}

private enum LegacyUpdateSweepError: Error {
    case ambiguous
    case filesystem(Int32)
}

final class LegacyUpdateArtifactSweeper {
    struct Snapshot: Equatable {
        var journal: LegacyUpdateSweepJournal
        var identity: UpdateFilesystemIdentity?
    }

    private let root: URL
    private let rootDescriptor: Int32
    private let rootIdentity: UpdateFilesystemIdentity
    private let trashDescriptor: Int32
    private let trashIdentity: UpdateFilesystemIdentity
    private let proof: UpdateActiveOperationProof
    private let now: Date
    private let validateGate: @Sendable () -> Bool
    private let observe: @Sendable (LegacyUpdateSweepEvent) throws -> Void
    private let journalName = ".legacy-update-sweep.json"
    private let temporaryName = ".legacy-update-sweep.json.tmp"

    init(
        root: URL,
        proof: UpdateActiveOperationProof,
        now: Date,
        validateGate: @escaping @Sendable () -> Bool,
        observe: @escaping @Sendable (LegacyUpdateSweepEvent) throws -> Void = { _ in }
    ) throws {
        self.root = root.standardizedFileURL
        self.proof = proof
        self.now = now
        self.validateGate = validateGate
        self.observe = observe
        let rootDescriptor = self.root.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard rootDescriptor >= 0 else { throw LegacyUpdateSweepError.filesystem(errno) }
        var rootInfo = stat()
        guard Darwin.fstat(rootDescriptor, &rootInfo) == 0,
              (rootInfo.st_mode & S_IFMT) == S_IFDIR else {
            let code = errno == 0 ? EINVAL : errno
            _ = Darwin.close(rootDescriptor)
            throw LegacyUpdateSweepError.filesystem(code)
        }
        let trashDescriptor = ".Trash".withCString {
            Darwin.openat(
                rootDescriptor,
                $0,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            )
        }
        guard trashDescriptor >= 0 else {
            _ = Darwin.close(rootDescriptor)
            throw LegacyUpdateSweepError.filesystem(errno)
        }
        var trashInfo = stat()
        guard Darwin.fstat(trashDescriptor, &trashInfo) == 0,
              (trashInfo.st_mode & S_IFMT) == S_IFDIR else {
            let code = errno == 0 ? EINVAL : errno
            _ = Darwin.close(trashDescriptor)
            _ = Darwin.close(rootDescriptor)
            throw LegacyUpdateSweepError.filesystem(code)
        }
        self.rootDescriptor = rootDescriptor
        self.rootIdentity = Self.identity(rootInfo)
        self.trashDescriptor = trashDescriptor
        self.trashIdentity = Self.identity(trashInfo)
    }

    deinit {
        _ = Darwin.close(trashDescriptor)
        _ = Darwin.close(rootDescriptor)
    }

    func run() throws -> LegacyUpdateSweepReport {
        var snapshot = try loadJournal()
        if snapshot.journal.complete {
            return LegacyUpdateSweepReport(
                disposition: .alreadyCompleted,
                finalizedObjects: 0,
                permanentlyRetainedAmbiguousEntries: 0
            )
        }
        let finalizer = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: validateGate
        )
        var finalized = try resumePersistedFinalizations(
            finalizer,
            snapshot: &snapshot
        )
        for record in snapshot.journal.records {
            try finish(record, snapshot: &snapshot, finalizer: finalizer)
            finalized += 1
        }

        var retained = 0
        for parent in [LegacyUpdateSweepRecord.Parent.downloads, .staging] {
            guard let descriptor = try openOptionalDirectory(parent.rawValue) else { continue }
            defer { _ = Darwin.close(descriptor) }
            for name in try directChildren(descriptor) {
                guard let expectedDirectory = acceptedType(name: name, parent: parent) else {
                    retained += 1
                    continue
                }
                var info = stat()
                guard name.withCString({
                    Darwin.fstatat(descriptor, $0, &info, AT_SYMLINK_NOFOLLOW)
                }) == 0 else {
                    retained += 1
                    continue
                }
                let kind = info.st_mode & S_IFMT
                guard (expectedDirectory && kind == S_IFDIR)
                        || (!expectedDirectory && kind == S_IFREG),
                      modificationDate(info) < now.addingTimeInterval(-86_400) else {
                    retained += 1
                    continue
                }
                let identity = UpdateFilesystemIdentity(
                    device: UInt64(bitPattern: Int64(info.st_dev)),
                    inode: UInt64(info.st_ino)
                )
                var stableInfo = stat()
                guard name.withCString({
                    Darwin.fstatat(descriptor, $0, &stableInfo, AT_SYMLINK_NOFOLLOW)
                }) == 0,
                UpdateFilesystemIdentity(
                    device: UInt64(bitPattern: Int64(stableInfo.st_dev)),
                    inode: UInt64(stableInfo.st_ino)
                ) == identity else {
                    retained += 1
                    continue
                }
                let record = LegacyUpdateSweepRecord(
                    id: UUID(),
                    parent: parent,
                    originalName: name,
                    quarantineName: UUID().uuidString,
                    identity: identity,
                    isDirectory: expectedDirectory,
                    moved: false
                )
                let expected = snapshot
                snapshot.journal.records.append(record)
                snapshot = try writeJournal(snapshot.journal, replacing: expected)
                try observe(.intentPersisted(record.id))
                try finish(record, snapshot: &snapshot, finalizer: finalizer)
                finalized += 1
            }
        }
        let expected = snapshot
        try observe(.recordsClearedBeforeMarker)
        snapshot.journal.complete = true
        _ = try writeJournal(snapshot.journal, replacing: expected)
        return LegacyUpdateSweepReport(
            disposition: .completed,
            finalizedObjects: finalized,
            permanentlyRetainedAmbiguousEntries: retained
        )
    }
}

private extension LegacyUpdateArtifactSweeper {
    func resumePersistedFinalizations(
        _ finalizer: UpdatePersistentFinalizationStore,
        snapshot: inout Snapshot
    ) throws -> Int {
        try validateJournal(snapshot.journal)
        let finalizations = try finalizer.records()
        var resumed = 0
        for finalization in finalizations {
            guard finalization.kind == .legacyQuarantine,
                  finalization.parent == .trash,
                  finalization.sources.allSatisfy({ source in
                      if case .legacyJournal = source { return true }
                      return false
                  }) else {
                throw LegacyUpdateSweepError.ambiguous
            }
            let sourceIDs = try finalization.sources.map { source -> UUID in
                guard case .legacyJournal(let recordKey) = source,
                      let id = UUID(uuidString: recordKey) else {
                    throw LegacyUpdateSweepError.ambiguous
                }
                return id
            }
            let matchingSources = snapshot.journal.records.filter {
                sourceIDs.contains($0.id)
            }
            guard matchingSources.count <= sourceIDs.count else {
                throw LegacyUpdateSweepError.ambiguous
            }
            if finalization.state == .prepared,
               matchingSources.count != sourceIDs.count {
                throw LegacyUpdateSweepError.ambiguous
            }
            for source in matchingSources {
                guard source.moved,
                      source.quarantineName == finalization.relativeName,
                      source.identity == finalization.identity else {
                    throw LegacyUpdateSweepError.ambiguous
                }
            }
            _ = try finalizer.finalize(recordID: finalization.id)
            try finalizer.compactDeleted(recordID: finalization.id) {
                var current = try loadJournal()
                let currentSources = current.journal.records.filter {
                    sourceIDs.contains($0.id)
                }
                for source in currentSources {
                    guard source.moved,
                          source.quarantineName == finalization.relativeName,
                          source.identity == finalization.identity else {
                        throw LegacyUpdateSweepError.ambiguous
                    }
                }
                if !currentSources.isEmpty {
                    let expected = current
                    current.journal.records.removeAll { sourceIDs.contains($0.id) }
                    snapshot = try writeJournal(current.journal, replacing: expected)
                }
                return true
            }
            resumed += 1
        }
        return resumed
    }

    func finish(
        _ supplied: LegacyUpdateSweepRecord,
        snapshot: inout Snapshot,
        finalizer: UpdatePersistentFinalizationStore
    ) throws {
        try validateJournal(snapshot.journal)
        guard let index = snapshot.journal.records.firstIndex(where: { $0.id == supplied.id }) else {
            throw LegacyUpdateSweepError.ambiguous
        }
        var record = snapshot.journal.records[index]
        let parentDescriptor = try openRequiredDirectory(record.parent.rawValue)
        defer { _ = Darwin.close(parentDescriptor) }
        let parentIdentity = try directoryIdentity(parentDescriptor)
        if !record.moved {
            let originalIdentity = entryIdentity(
                record.originalName,
                directory: parentDescriptor
            )
            let quarantineIdentity = entryIdentity(
                record.quarantineName,
                directory: trashDescriptor
            )
            if originalIdentity == record.identity && quarantineIdentity == nil {
                try assertGate()
                try assertNamespaceBindings(
                    parentName: record.parent.rawValue,
                    parentDescriptor: parentDescriptor,
                    parentIdentity: parentIdentity
                )
                guard record.originalName.withCString({ source in
                    record.quarantineName.withCString { destination in
                        Darwin.renameatx_np(
                            parentDescriptor,
                            source,
                            trashDescriptor,
                            destination,
                            UInt32(RENAME_EXCL)
                        )
                    }
                }) == 0,
                Darwin.fsync(parentDescriptor) == 0,
                Darwin.fsync(trashDescriptor) == 0 else {
                    throw LegacyUpdateSweepError.filesystem(errno)
                }
                try assertNamespaceBindings(
                    parentName: record.parent.rawValue,
                    parentDescriptor: parentDescriptor,
                    parentIdentity: parentIdentity
                )
                try assertGate()
                try observe(.renameCompletedBeforeMovedPublication(record.id))
            } else if originalIdentity == nil && quarantineIdentity == record.identity {
                // The exclusive rename and parent sync completed before the
                // moved-state CAS. The exact journal identity owns this retry.
            } else {
                throw LegacyUpdateSweepError.ambiguous
            }
            guard entryIdentity(record.originalName, directory: parentDescriptor) == nil,
                  entryIdentity(record.quarantineName, directory: trashDescriptor)
                    == record.identity else {
                throw LegacyUpdateSweepError.ambiguous
            }
            let expected = snapshot
            record.moved = true
            snapshot.journal.records[index] = record
            snapshot = try writeJournal(snapshot.journal, replacing: expected)
        } else {
            let quarantineIdentity = entryIdentity(
                record.quarantineName,
                directory: trashDescriptor
            )
            let persistedDeletionProof = try finalizer.records().contains { finalization in
                finalization.parent == .trash
                    && finalization.relativeName == record.quarantineName
                    && finalization.identity == record.identity
                    && finalization.sources.contains(
                        .legacyJournal(recordKey: record.id.uuidString)
                    )
            }
            guard entryIdentity(record.originalName, directory: parentDescriptor) == nil,
                  quarantineIdentity == record.identity
                    || (quarantineIdentity == nil && persistedDeletionProof) else {
                throw LegacyUpdateSweepError.ambiguous
            }
        }
        let finalization = try finalizer.prepare(
            kind: .legacyQuarantine,
            parent: .trash,
            relativeName: record.quarantineName,
            identity: record.identity,
            source: .legacyJournal(recordKey: record.id.uuidString),
            proof: proof
        )
        _ = try finalizer.finalize(recordID: finalization.id)
        try observe(.deleteCompletedBeforeSourceRemoval(record.id))
        try finalizer.compactDeleted(recordID: finalization.id) {
            var current = try loadJournal()
            guard let currentIndex = current.journal.records.firstIndex(where: {
                $0 == record
            }) else { return true }
            let expected = current
            current.journal.records.remove(at: currentIndex)
            snapshot = try writeJournal(current.journal, replacing: expected)
            return true
        }
    }

    func acceptedType(
        name: String,
        parent: LegacyUpdateSweepRecord.Parent
    ) -> Bool? {
        switch parent {
        case .downloads:
            return UUID(uuidString: name)?.uuidString == name ? true : nil
        case .staging:
            if safeVersion(name) { return true }
            let prefix = "install-"
            let suffix = ".zsh"
            guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
            let version = String(name.dropFirst(prefix.count).dropLast(suffix.count))
            return safeVersion(version) ? false : nil
        }
    }

    func safeVersion(_ value: String) -> Bool {
        value.contains(".")
            && value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && $0.unicodeScalars.allSatisfy {
                    (48...57).contains($0.value)
                }
            }
    }

    func modificationDate(_ info: stat) -> Date {
        Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
            + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)
    }

    func openOptionalDirectory(_ name: String) throws -> Int32? {
        let descriptor = name.withCString {
            Darwin.openat(
                rootDescriptor,
                $0,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            )
        }
        if descriptor >= 0 { return descriptor }
        if errno == ENOENT { return nil }
        throw LegacyUpdateSweepError.ambiguous
    }

    func openRequiredDirectory(_ name: String) throws -> Int32 {
        guard let descriptor = try openOptionalDirectory(name) else {
            throw LegacyUpdateSweepError.ambiguous
        }
        return descriptor
    }

    func directChildren(_ descriptor: Int32) throws -> [String] {
        let duplicate = Darwin.fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
        guard duplicate >= 0, let directory = Darwin.fdopendir(duplicate) else {
            if duplicate >= 0 { _ = Darwin.close(duplicate) }
            throw LegacyUpdateSweepError.filesystem(errno)
        }
        defer { Darwin.closedir(directory) }
        var names: [String] = []
        errno = 0
        while let entry = Darwin.readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            if name != "." && name != ".." { names.append(name) }
            errno = 0
        }
        guard errno == 0 else { throw LegacyUpdateSweepError.filesystem(errno) }
        return names
    }

    func entryIdentity(_ name: String, directory: Int32) -> UpdateFilesystemIdentity? {
        var info = stat()
        guard name.withCString({
            Darwin.fstatat(directory, $0, &info, AT_SYMLINK_NOFOLLOW)
        }) == 0 else { return nil }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }

    func assertGate() throws {
        guard validateGate() else { throw LegacyUpdateSweepError.ambiguous }
    }

    func assertNamespaceBindings(
        parentName: String,
        parentDescriptor: Int32,
        parentIdentity: UpdateFilesystemIdentity
    ) throws {
        try assertChildDirectoryBinding(
            name: parentName,
            descriptor: parentDescriptor,
            identity: parentIdentity
        )
        try assertChildDirectoryBinding(
            name: ".Trash",
            descriptor: trashDescriptor,
            identity: trashIdentity
        )
    }

    func assertRootBinding() throws {
        guard try directoryIdentity(rootDescriptor) == rootIdentity else {
            throw LegacyUpdateSweepError.ambiguous
        }
        let current = root.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard current >= 0 else { throw LegacyUpdateSweepError.ambiguous }
        defer { _ = Darwin.close(current) }
        guard try directoryIdentity(current) == rootIdentity else {
            throw LegacyUpdateSweepError.ambiguous
        }
    }

    func assertChildDirectoryBinding(
        name: String,
        descriptor: Int32,
        identity: UpdateFilesystemIdentity
    ) throws {
        try assertRootBinding()
        guard try directoryIdentity(descriptor) == identity else {
            throw LegacyUpdateSweepError.ambiguous
        }
        var pathInfo = stat()
        guard name.withCString({
            Darwin.fstatat(rootDescriptor, $0, &pathInfo, AT_SYMLINK_NOFOLLOW)
        }) == 0,
        (pathInfo.st_mode & S_IFMT) == S_IFDIR,
        Self.identity(pathInfo) == identity else {
            throw LegacyUpdateSweepError.ambiguous
        }
        let current = name.withCString {
            Darwin.openat(
                rootDescriptor,
                $0,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            )
        }
        guard current >= 0 else { throw LegacyUpdateSweepError.ambiguous }
        defer { _ = Darwin.close(current) }
        guard try directoryIdentity(current) == identity else {
            throw LegacyUpdateSweepError.ambiguous
        }
    }

    func directoryIdentity(_ descriptor: Int32) throws -> UpdateFilesystemIdentity {
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR else {
            throw LegacyUpdateSweepError.ambiguous
        }
        return Self.identity(info)
    }

    static func identity(_ info: stat) -> UpdateFilesystemIdentity {
        UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }

    func loadJournal() throws -> Snapshot {
        try assertRootBinding()
        let descriptor = journalName.withCString {
            Darwin.openat(rootDescriptor, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            if errno == ENOENT {
                return Snapshot(
                    journal: LegacyUpdateSweepJournal(complete: false, records: []),
                    identity: nil
                )
            }
            throw LegacyUpdateSweepError.ambiguous
        }
        defer { _ = Darwin.close(descriptor) }
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG else {
            throw LegacyUpdateSweepError.ambiguous
        }
        let identity = UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
        guard entryIdentity(journalName, directory: rootDescriptor) == identity else {
            throw LegacyUpdateSweepError.ambiguous
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw LegacyUpdateSweepError.filesystem(errno)
            }
            data.append(buffer, count: count)
        }
        guard entryIdentity(journalName, directory: rootDescriptor) == identity,
              let journal = try? decodeAndValidateJournal(data) else {
            throw LegacyUpdateSweepError.ambiguous
        }
        try assertRootBinding()
        return Snapshot(journal: journal, identity: identity)
    }

    func writeJournal(
        _ journal: LegacyUpdateSweepJournal,
        replacing expected: Snapshot
    ) throws -> Snapshot {
        try validateJournal(journal)
        try assertRootBinding()
        guard try loadJournal() == expected,
              entryIdentity(temporaryName, directory: rootDescriptor) == nil else {
            throw LegacyUpdateSweepError.ambiguous
        }
        try assertGate()
        try assertRootBinding()
        let descriptor = temporaryName.withCString {
            Darwin.openat(
                rootDescriptor,
                $0,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                S_IRUSR | S_IWUSR
            )
        }
        guard descriptor >= 0 else { throw LegacyUpdateSweepError.filesystem(errno) }
        let data = try JSONEncoder().encode(journal)
        do {
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let count = Darwin.write(
                        descriptor,
                        bytes.baseAddress!.advanced(by: offset),
                        bytes.count - offset
                    )
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw LegacyUpdateSweepError.filesystem(errno)
                    }
                    guard count > 0 else { throw LegacyUpdateSweepError.filesystem(EIO) }
                    offset += count
                }
            }
            guard Darwin.fsync(descriptor) == 0 else {
                throw LegacyUpdateSweepError.filesystem(errno)
            }
        } catch {
            _ = Darwin.close(descriptor)
            throw error
        }
        var tempInfo = stat()
        guard Darwin.fstat(descriptor, &tempInfo) == 0 else {
            _ = Darwin.close(descriptor)
            throw LegacyUpdateSweepError.filesystem(errno)
        }
        _ = Darwin.close(descriptor)
        let identity = UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(tempInfo.st_dev)),
            inode: UInt64(tempInfo.st_ino)
        )
        guard try loadJournal() == expected,
              entryIdentity(temporaryName, directory: rootDescriptor) == identity else {
            throw LegacyUpdateSweepError.ambiguous
        }
        try assertGate()
        try assertRootBinding()
        guard temporaryName.withCString({ source in
            journalName.withCString { destination in
                Darwin.renameat(rootDescriptor, source, rootDescriptor, destination)
            }
        }) == 0,
        Darwin.fsync(rootDescriptor) == 0 else {
            throw LegacyUpdateSweepError.filesystem(errno)
        }
        try assertRootBinding()
        try assertGate()
        return Snapshot(journal: journal, identity: identity)
    }

    func decodeAndValidateJournal(_ data: Data) throws -> LegacyUpdateSweepJournal {
        try validateStrictJournalSchema(data)
        let journal = try JSONDecoder().decode(LegacyUpdateSweepJournal.self, from: data)
        try validateJournal(journal)
        return journal
    }

    func validateStrictJournalSchema(_ data: Data) throws {
        guard let journal = try JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              Set(journal.keys).isSubset(of: ["complete", "records"]),
              let records = journal["records"] as? [Any] else {
            throw LegacyUpdateSweepError.ambiguous
        }
        for value in records {
            guard let record = value as? [String: Any],
                  Set(record.keys).isSubset(of: [
                    "id",
                    "parent",
                    "originalName",
                    "quarantineName",
                    "identity",
                    "isDirectory",
                    "moved",
                  ]),
                  let identity = record["identity"] as? [String: Any],
                  Set(identity.keys).isSubset(of: ["device", "inode"]) else {
                throw LegacyUpdateSweepError.ambiguous
            }
        }
    }

    func validateJournal(_ journal: LegacyUpdateSweepJournal) throws {
        guard !journal.complete || journal.records.isEmpty else {
            throw LegacyUpdateSweepError.ambiguous
        }
        var ids: Set<UUID> = []
        var originalKeys: Set<String> = []
        var quarantineNames: Set<String> = []
        var identities: Set<String> = []
        for record in journal.records {
            guard let expectedDirectory = acceptedType(
                name: record.originalName,
                parent: record.parent
            ),
            expectedDirectory == record.isDirectory,
            UUID(uuidString: record.quarantineName)?.uuidString == record.quarantineName,
            record.identity.device != 0,
            record.identity.inode != 0,
            ids.insert(record.id).inserted,
            originalKeys.insert("\(record.parent.rawValue):\(record.originalName)").inserted,
            quarantineNames.insert(record.quarantineName).inserted,
            identities.insert("\(record.identity.device):\(record.identity.inode)").inserted else {
                throw LegacyUpdateSweepError.ambiguous
            }
        }
    }
}
