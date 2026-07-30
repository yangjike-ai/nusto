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
    case beforeJournalMutation(LegacyJournalMutationKind)
    case journalFileSynced
}

enum LegacyJournalMutationKind: Equatable, Sendable {
    case intent
    case moved
    case sourceRemoval
    case complete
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
        var authority: UpdateJournalFixedAuthority
    }

    struct NamespaceBinding {
        enum State {
            case missing
            case directory(descriptor: Int32, identity: UpdateFilesystemIdentity)
        }

        let name: String
        let state: State
    }

    struct NamespaceSnapshot {
        let parents: [LegacyUpdateSweepRecord.Parent: NamespaceBinding]
        let trash: NamespaceBinding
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
        let namespaces = try pinNamespaceSnapshot()
        defer { closeNamespaceSnapshot(namespaces) }
        var snapshot = try loadJournal()
        try discardProvenTemporaryJournal(successorOf: snapshot)
        snapshot = try loadJournal()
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
            snapshot: &snapshot,
            namespaces: namespaces
        )
        for record in snapshot.journal.records {
            try finish(
                record,
                snapshot: &snapshot,
                finalizer: finalizer,
                namespaces: namespaces
            )
            finalized += 1
        }

        var retained = 0
        for parent in [LegacyUpdateSweepRecord.Parent.downloads, .staging] {
            guard let binding = namespaces.parents[parent],
                  case .directory(let descriptor, _) = binding.state else { continue }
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
                snapshot = try writeJournal(
                    snapshot.journal,
                    replacing: expected,
                    mutation: .intent,
                    namespaces: namespaces,
                    requiredParents: [parent]
                )
                try observe(.intentPersisted(record.id))
                try finish(
                    record,
                    snapshot: &snapshot,
                    finalizer: finalizer,
                    namespaces: namespaces
                )
                finalized += 1
            }
        }
        let expected = snapshot
        try observe(.recordsClearedBeforeMarker)
        snapshot.journal.complete = true
        _ = try writeJournal(
            snapshot.journal,
            replacing: expected,
            mutation: .complete,
            namespaces: namespaces,
            requiredParents: [.downloads, .staging]
        )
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
        snapshot: inout Snapshot,
        namespaces: NamespaceSnapshot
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
                    snapshot = try writeJournal(
                        current.journal,
                        replacing: expected,
                        mutation: .sourceRemoval,
                        namespaces: namespaces,
                        requiredParents: Set(currentSources.map(\.parent))
                    )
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
        finalizer: UpdatePersistentFinalizationStore,
        namespaces: NamespaceSnapshot
    ) throws {
        try validateJournal(snapshot.journal)
        guard let index = snapshot.journal.records.firstIndex(where: { $0.id == supplied.id }) else {
            throw LegacyUpdateSweepError.ambiguous
        }
        var record = snapshot.journal.records[index]
        guard let parentBinding = namespaces.parents[record.parent],
              case .directory(let parentDescriptor, _) = parentBinding.state else {
            throw LegacyUpdateSweepError.ambiguous
        }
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
                try assertNamespaceSnapshot(
                    namespaces,
                    requiredParents: [record.parent]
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
                try assertNamespaceSnapshot(
                    namespaces,
                    requiredParents: [record.parent]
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
            snapshot = try writeJournal(
                snapshot.journal,
                replacing: expected,
                mutation: .moved,
                namespaces: namespaces,
                requiredParents: [record.parent]
            )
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
            snapshot = try writeJournal(
                current.journal,
                replacing: expected,
                mutation: .sourceRemoval,
                namespaces: namespaces,
                requiredParents: [record.parent]
            )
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

    func pinNamespaceSnapshot() throws -> NamespaceSnapshot {
        try assertRootBinding()
        var parents: [LegacyUpdateSweepRecord.Parent: NamespaceBinding] = [:]
        do {
            for parent in [LegacyUpdateSweepRecord.Parent.downloads, .staging] {
                parents[parent] = try pinChildNamespace(parent.rawValue)
            }
            let snapshot = NamespaceSnapshot(
                parents: parents,
                trash: NamespaceBinding(
                    name: ".Trash",
                    state: .directory(
                        descriptor: trashDescriptor,
                        identity: trashIdentity
                    )
                )
            )
            try assertNamespaceSnapshot(
                snapshot,
                requiredParents: [.downloads, .staging]
            )
            return snapshot
        } catch {
            for binding in parents.values {
                if case .directory(let descriptor, _) = binding.state {
                    _ = Darwin.close(descriptor)
                }
            }
            throw error
        }
    }

    func pinChildNamespace(_ name: String) throws -> NamespaceBinding {
        var pathInfo = stat()
        let status = name.withCString {
            Darwin.fstatat(rootDescriptor, $0, &pathInfo, AT_SYMLINK_NOFOLLOW)
        }
        if status != 0 {
            guard errno == ENOENT else { throw LegacyUpdateSweepError.ambiguous }
            return NamespaceBinding(name: name, state: .missing)
        }
        guard (pathInfo.st_mode & S_IFMT) == S_IFDIR else {
            throw LegacyUpdateSweepError.ambiguous
        }
        let descriptor = name.withCString {
            Darwin.openat(
                rootDescriptor,
                $0,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            )
        }
        guard descriptor >= 0 else { throw LegacyUpdateSweepError.ambiguous }
        let identity = Self.identity(pathInfo)
        do {
            guard try directoryIdentity(descriptor) == identity else {
                throw LegacyUpdateSweepError.ambiguous
            }
            return NamespaceBinding(
                name: name,
                state: .directory(descriptor: descriptor, identity: identity)
            )
        } catch {
            _ = Darwin.close(descriptor)
            throw error
        }
    }

    func closeNamespaceSnapshot(_ snapshot: NamespaceSnapshot) {
        for binding in snapshot.parents.values {
            if case .directory(let descriptor, _) = binding.state {
                _ = Darwin.close(descriptor)
            }
        }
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

    func assertNamespaceSnapshot(
        _ snapshot: NamespaceSnapshot,
        requiredParents: Set<LegacyUpdateSweepRecord.Parent>
    ) throws {
        try assertNamespaceBinding(snapshot.trash)
        for parent in requiredParents {
            guard let binding = snapshot.parents[parent] else {
                throw LegacyUpdateSweepError.ambiguous
            }
            try assertNamespaceBinding(binding)
        }
    }

    func assertNamespaceBinding(_ binding: NamespaceBinding) throws {
        switch binding.state {
        case .missing:
            try assertRootBinding()
            var info = stat()
            let result = binding.name.withCString {
                Darwin.fstatat(rootDescriptor, $0, &info, AT_SYMLINK_NOFOLLOW)
            }
            guard result != 0, errno == ENOENT else {
                throw LegacyUpdateSweepError.ambiguous
            }
        case .directory(let descriptor, let identity):
            try assertChildDirectoryBinding(
                name: binding.name,
                descriptor: descriptor,
                identity: identity
            )
        }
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
                    authority: .missing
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
        let diskIdentity = UpdateJournalDiskIdentity(info)
        guard entryIdentity(journalName, directory: rootDescriptor) == identity,
              entryDiskIdentity(journalName, directory: rootDescriptor)
                == diskIdentity else {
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
              entryDiskIdentity(journalName, directory: rootDescriptor)
                == diskIdentity else {
            throw LegacyUpdateSweepError.ambiguous
        }
        let journal: LegacyUpdateSweepJournal
        let authority: UpdateJournalFixedAuthority
        do {
            if UpdateJournalProtocolV2.isEnvelope(data) {
                let envelope = try UpdateJournalProtocolV2.decodeEnvelope(
                    LegacyUpdateSweepJournal.self,
                    from: data,
                    validatePayloadSchema: validateStrictJournalSchema
                )
                try validateJournal(envelope.payload)
                journal = envelope.payload
                authority = UpdateJournalProtocolV2.authority(
                    for: envelope,
                    fileIdentity: diskIdentity,
                    data: data
                )
            } else {
                journal = try decodeAndValidateJournal(data)
                authority = .legacy(
                    fileIdentity: diskIdentity,
                    contentSHA256: UpdateJournalProtocolV2.digest(data)
                )
            }
        } catch {
            throw LegacyUpdateSweepError.ambiguous
        }
        try assertRootBinding()
        return Snapshot(journal: journal, authority: authority)
    }

    func writeJournal(
        _ journal: LegacyUpdateSweepJournal,
        replacing expected: Snapshot,
        mutation: LegacyJournalMutationKind,
        namespaces: NamespaceSnapshot,
        requiredParents: Set<LegacyUpdateSweepRecord.Parent>
    ) throws -> Snapshot {
        try validateJournal(journal)
        try assertNamespaceSnapshot(namespaces, requiredParents: requiredParents)
        guard try loadJournal() == expected else {
            throw LegacyUpdateSweepError.ambiguous
        }
        try discardProvenTemporaryJournal(successorOf: expected)
        guard try loadJournal() == expected,
              entryIdentity(temporaryName, directory: rootDescriptor) == nil else {
            throw LegacyUpdateSweepError.ambiguous
        }
        let envelope = try UpdateJournalProtocolV2.makeEnvelope(
            payload: journal,
            replacing: expected.authority
        )
        let data = try JSONEncoder().encode(envelope)
        try observe(.beforeJournalMutation(mutation))
        try assertNamespaceSnapshot(namespaces, requiredParents: requiredParents)
        try assertGate()
        try assertNamespaceSnapshot(namespaces, requiredParents: requiredParents)
        let descriptor = temporaryName.withCString {
            Darwin.openat(
                rootDescriptor,
                $0,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                S_IRUSR | S_IWUSR
            )
        }
        guard descriptor >= 0 else { throw LegacyUpdateSweepError.filesystem(errno) }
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
            try observe(.journalFileSynced)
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
        let diskIdentity = UpdateJournalDiskIdentity(tempInfo)
        guard try loadJournal() == expected,
              entryIdentity(temporaryName, directory: rootDescriptor) == identity,
              entryDiskIdentity(temporaryName, directory: rootDescriptor)
                == diskIdentity else {
            throw LegacyUpdateSweepError.ambiguous
        }
        try assertNamespaceSnapshot(namespaces, requiredParents: requiredParents)
        try assertGate()
        try assertNamespaceSnapshot(namespaces, requiredParents: requiredParents)
        guard temporaryName.withCString({ source in
            journalName.withCString { destination in
                Darwin.renameat(rootDescriptor, source, rootDescriptor, destination)
            }
        }) == 0,
        Darwin.fsync(rootDescriptor) == 0 else {
            throw LegacyUpdateSweepError.filesystem(errno)
        }
        try assertNamespaceSnapshot(namespaces, requiredParents: requiredParents)
        try assertGate()
        try assertNamespaceSnapshot(namespaces, requiredParents: requiredParents)
        return Snapshot(
            journal: journal,
            authority: UpdateJournalProtocolV2.authority(
                for: envelope,
                fileIdentity: diskIdentity,
                data: data
            )
        )
    }

    func discardProvenTemporaryJournal(successorOf fixed: Snapshot) throws {
        guard let pathIdentity = entryDiskIdentity(
            temporaryName,
            directory: rootDescriptor
        ) else { return }
        let descriptor = temporaryName.withCString {
            Darwin.openat(rootDescriptor, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw LegacyUpdateSweepError.ambiguous }
        defer { _ = Darwin.close(descriptor) }
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              UpdateJournalDiskIdentity(info) == pathIdentity else {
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
        let envelope: UpdateJournalEnvelopeV2<LegacyUpdateSweepJournal>
        do {
            envelope = try UpdateJournalProtocolV2.decodeEnvelope(
                LegacyUpdateSweepJournal.self,
                from: data,
                validatePayloadSchema: validateStrictJournalSchema
            )
            try validateJournal(envelope.payload)
        } catch {
            throw LegacyUpdateSweepError.ambiguous
        }
        guard UpdateJournalProtocolV2.provesSuccessor(
            envelope,
            of: fixed.authority
        ) else {
            throw LegacyUpdateSweepError.ambiguous
        }
        try assertRootBinding()
        try assertGate()
        guard entryDiskIdentity(temporaryName, directory: rootDescriptor)
                == pathIdentity,
              temporaryName.withCString({
                Darwin.unlinkat(rootDescriptor, $0, 0)
              }) == 0,
              Darwin.fsync(rootDescriptor) == 0 else {
            throw LegacyUpdateSweepError.ambiguous
        }
        try assertRootBinding()
        try assertGate()
    }

    func entryDiskIdentity(
        _ name: String,
        directory: Int32
    ) -> UpdateJournalDiskIdentity? {
        var info = stat()
        guard name.withCString({
            Darwin.fstatat(directory, $0, &info, AT_SYMLINK_NOFOLLOW)
        }) == 0 else { return nil }
        return UpdateJournalDiskIdentity(info)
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
