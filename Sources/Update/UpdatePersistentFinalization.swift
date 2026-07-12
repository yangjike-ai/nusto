import Darwin
import Foundation

enum UpdateFinalizationObjectKind: String, Codable, Sendable {
    case artifactQuarantine
    case retiredLock
    case ownedCandidate
    case installedRetiredLock
    case legacyQuarantine
}

enum UpdateFinalizationParent: String, Codable, Sendable {
    case updatesRoot
    case trash
}

enum UpdateFinalizationSource: Codable, Equatable, Sendable {
    case manifestQuarantine(lockRelativeName: String, recordKey: String)
    case manifestRetiredLock(lockRelativeName: String, recordKey: String)
    case candidateJournalOwned(recordKey: String)
    case lockRetirementJournal(recordKey: String)
    case legacyJournal(recordKey: String)
    case canonicalLock(lockRelativeName: String)
}

struct UpdateActiveOperationProof: Codable, Equatable, Sendable {
    let currentInstance: UpdateProcessIdentity
    let checkedAt: Date
    let completedInstallTransactionID: UUID?
    let completedInstallTargetVersion: String?
    let completedInstallHandoffToken: UUID?
    let completedInstallCurrentArtifactRecord: UpdateArtifactQuarantineRecord?
    let canonicalRecoveryTransactionID: UUID?
    let canonicalRecoveryLockIdentity: UpdateFilesystemIdentity?

    init(
        currentInstance: UpdateProcessIdentity,
        checkedAt: Date,
        completedInstallTransactionID: UUID? = nil,
        completedInstallTargetVersion: String? = nil,
        completedInstallHandoffToken: UUID? = nil,
        completedInstallCurrentArtifactRecord: UpdateArtifactQuarantineRecord? = nil,
        canonicalRecoveryTransactionID: UUID? = nil,
        canonicalRecoveryLockIdentity: UpdateFilesystemIdentity? = nil
    ) {
        self.currentInstance = currentInstance
        self.checkedAt = checkedAt
        self.completedInstallTransactionID = completedInstallTransactionID
        self.completedInstallTargetVersion = completedInstallTargetVersion
        self.completedInstallHandoffToken = completedInstallHandoffToken
        self.completedInstallCurrentArtifactRecord = completedInstallCurrentArtifactRecord
        self.canonicalRecoveryTransactionID = canonicalRecoveryTransactionID
        self.canonicalRecoveryLockIdentity = canonicalRecoveryLockIdentity
    }
}

enum UpdateFinalizationState: String, Codable, Sendable {
    case prepared
    case deleted
}

struct UpdateFinalizationRecord: Codable, Equatable, Sendable {
    let id: UUID
    let kind: UpdateFinalizationObjectKind
    let parent: UpdateFinalizationParent
    let relativeName: String
    let identity: UpdateFilesystemIdentity
    var sources: [UpdateFinalizationSource]
    var proof: UpdateActiveOperationProof
    var state: UpdateFinalizationState
}

struct UpdateFinalizationJournal: Codable, Equatable, Sendable {
    var records: [UpdateFinalizationRecord]
}

enum UpdateFinalizationResult: Equatable, Sendable {
    case deleted
}

enum UpdateFinalizationEvent: Equatable, Sendable {
    case beforeEntryMutation(String)
    case afterEntryMutation(String)
    case afterObjectRemovalBeforeOutcome
    case journalFileSynced
}

enum UpdatePersistentFinalizationError: Error {
    case invalidRoot(URL)
    case invalidRecord
    case malformedJournal
    case staleGateOrRoot
    case identityMismatch
    case filesystem(URL, Int32)
}

final class UpdatePersistentFinalizationStore {
    struct FileIdentity: Codable, Equatable {
        let device: UInt64
        let inode: UInt64

        init(_ info: stat) {
            device = UInt64(bitPattern: Int64(info.st_dev))
            inode = UInt64(info.st_ino)
        }

        init(_ identity: UpdateFilesystemIdentity) {
            device = identity.device
            inode = identity.inode
        }
    }

    struct JournalSnapshot: Equatable {
        var records: [UpdateFinalizationRecord]
        var identity: FileIdentity?
    }

    struct OpenedParent {
        let descriptor: Int32
        let identity: FileIdentity
    }

    struct DirectoryBinding {
        let parentDescriptor: Int32
        let name: String
        let descriptor: Int32
        let identity: FileIdentity
    }

    enum EntryStatus {
        case missing
        case present(stat)
    }

    enum StrictSchemaError: Error {
        case invalidShape
    }

    private let root: URL
    private let rootDescriptor: Int32
    private let rootIdentity: FileIdentity
    private let validateGate: @Sendable () -> Bool
    private let observe: @Sendable (UpdateFinalizationEvent) throws -> Void
    private let operationLock = NSLock()
    private let journalName = ".update-finalization.json"
    private let temporaryJournalName = ".update-finalization.json.tmp"

    init(
        root suppliedRoot: URL,
        validateGate: @escaping @Sendable () -> Bool,
        observe: @escaping @Sendable (UpdateFinalizationEvent) throws -> Void = { _ in }
    ) throws {
        let root = suppliedRoot.standardizedFileURL
        guard root.isFileURL, root.path.hasPrefix("/"), root.path != "/" else {
            throw UpdatePersistentFinalizationError.invalidRoot(root)
        }
        let descriptor = root.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            throw UpdatePersistentFinalizationError.filesystem(root, errno)
        }
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR else {
            let code = errno == 0 ? EINVAL : errno
            _ = Darwin.close(descriptor)
            throw UpdatePersistentFinalizationError.filesystem(root, code)
        }
        self.root = root
        self.rootDescriptor = descriptor
        self.rootIdentity = FileIdentity(info)
        self.validateGate = validateGate
        self.observe = observe
    }

    deinit {
        _ = Darwin.close(rootDescriptor)
    }

    func records() throws -> [UpdateFinalizationRecord] {
        try operationLock.withLock {
            try revalidateRootAndGate(topParent: nil)
            return try loadJournal().records
        }
    }

    func prepare(
        kind: UpdateFinalizationObjectKind,
        parent: UpdateFinalizationParent,
        relativeName: String,
        identity: UpdateFilesystemIdentity,
        source: UpdateFinalizationSource,
        proof: UpdateActiveOperationProof
    ) throws -> UpdateFinalizationRecord {
        try prepare(
            kind: kind,
            parent: parent,
            relativeName: relativeName,
            identity: identity,
            sources: [source],
            proof: proof
        )
    }

    func prepare(
        kind: UpdateFinalizationObjectKind,
        parent: UpdateFinalizationParent,
        relativeName: String,
        identity: UpdateFilesystemIdentity,
        sources: [UpdateFinalizationSource],
        proof: UpdateActiveOperationProof
    ) throws -> UpdateFinalizationRecord {
        try operationLock.withLock {
            let sources = try normalizedSources(sources)
            guard !sources.isEmpty else {
                throw UpdatePersistentFinalizationError.invalidRecord
            }
            let proposedRecord = UpdateFinalizationRecord(
                id: UUID(),
                kind: kind,
                parent: parent,
                relativeName: relativeName,
                identity: identity,
                sources: sources,
                proof: proof,
                state: .prepared
            )
            if kind == .installedRetiredLock {
                guard completeInstalledRetirementProof(proof) else {
                    throw UpdatePersistentFinalizationError.invalidRecord
                }
            }
            var snapshot = try loadJournal()
            let matchingSource = snapshot.records.filter { record in
                record.sources.contains { sources.contains($0) }
            }
            if let existing = matchingSource.first {
                guard matchingSource.allSatisfy({ $0.id == existing.id }),
                      existing.kind == kind,
                      existing.parent == parent,
                      existing.relativeName == relativeName,
                      existing.identity == identity,
                      existing.proof == proof else {
                    throw UpdatePersistentFinalizationError.invalidRecord
                }
                let mergedSources = try normalizedSources(existing.sources + sources)
                guard let existingIndex = snapshot.records.firstIndex(where: {
                    $0.id == existing.id
                }) else {
                    throw UpdatePersistentFinalizationError.invalidRecord
                }
                if mergedSources == existing.sources { return existing }
                guard existing.state == .prepared else {
                    throw UpdatePersistentFinalizationError.invalidRecord
                }
                let expected = snapshot
                snapshot.records[existingIndex].sources = mergedSources
                guard (try? validateRecordSemantics(snapshot.records[existingIndex])) != nil else {
                    throw UpdatePersistentFinalizationError.invalidRecord
                }
                snapshot = try writeJournal(snapshot.records, replacing: expected)
                guard let written = snapshot.records.first(where: { $0.id == existing.id }) else {
                    throw UpdatePersistentFinalizationError.malformedJournal
                }
                return written
            }

            if let objectIndex = snapshot.records.firstIndex(where: {
                $0.kind == kind
                    && $0.parent == parent
                    && $0.relativeName == relativeName
                    && $0.identity == identity
            }) {
                guard snapshot.records[objectIndex].state == .prepared,
                      snapshot.records[objectIndex].proof == proof else {
                    throw UpdatePersistentFinalizationError.invalidRecord
                }
                let expected = snapshot
                snapshot.records[objectIndex].sources = try normalizedSources(
                    snapshot.records[objectIndex].sources + sources
                )
                guard (try? validateRecordSemantics(snapshot.records[objectIndex])) != nil else {
                    throw UpdatePersistentFinalizationError.invalidRecord
                }
                snapshot = try writeJournal(snapshot.records, replacing: expected)
                return snapshot.records[objectIndex]
            }

            guard (try? validateRecordSemantics(proposedRecord)) != nil else {
                throw UpdatePersistentFinalizationError.invalidRecord
            }

            let openedParent = try openTopParent(parent)
            defer { _ = Darwin.close(openedParent.descriptor) }
            try revalidateRootAndGate(topParent: (parent, openedParent))
            guard case .present(let info) = try entryStatus(
                named: relativeName,
                in: openedParent.descriptor
            ), FileIdentity(info) == FileIdentity(identity) else {
                throw UpdatePersistentFinalizationError.identityMismatch
            }
            let record = proposedRecord
            snapshot = try writeJournal(snapshot.records + [record], replacing: snapshot)
            guard snapshot.records.contains(record) else {
                throw UpdatePersistentFinalizationError.malformedJournal
            }
            return record
        }
    }

    func finalize(
        recordID: UUID,
        afterObjectRemovalBeforeOutcome: () throws -> Void = {}
    ) throws -> UpdateFinalizationResult {
        try operationLock.withLock {
            var snapshot = try loadJournal()
            guard let index = snapshot.records.firstIndex(where: { $0.id == recordID }) else {
                throw UpdatePersistentFinalizationError.invalidRecord
            }
            if snapshot.records[index].state == .deleted { return .deleted }
            let record = snapshot.records[index]
            let openedParent = try openTopParent(record.parent)
            defer { _ = Darwin.close(openedParent.descriptor) }
            try revalidateRootAndGate(topParent: (record.parent, openedParent))

            switch try entryStatus(named: record.relativeName, in: openedParent.descriptor) {
            case .missing:
                break
            case .present(let info):
                guard FileIdentity(info) == FileIdentity(record.identity) else {
                    throw UpdatePersistentFinalizationError.identityMismatch
                }
                try deleteEntry(
                    named: record.relativeName,
                    relativePath: record.relativeName,
                    in: openedParent.descriptor,
                    expected: FileIdentity(record.identity),
                    topParent: (record.parent, openedParent),
                    directoryBindings: [],
                    isTopLevel: true
                )
                try observe(.afterObjectRemovalBeforeOutcome)
                try afterObjectRemovalBeforeOutcome()
            }

            let preparedSnapshot = snapshot
            snapshot.records[index].state = .deleted
            snapshot = try writeJournal(snapshot.records, replacing: preparedSnapshot)
            guard snapshot.records[index].state == .deleted else {
                throw UpdatePersistentFinalizationError.malformedJournal
            }
            return .deleted
        }
    }

    func upgradePreparedProof(
        expected: UpdateFinalizationRecord,
        to proof: UpdateActiveOperationProof
    ) throws -> UpdateFinalizationRecord {
        try operationLock.withLock {
            var snapshot = try loadJournal()
            guard expected.state == .prepared,
                  expected.kind == .installedRetiredLock,
                  completeInstalledRetirementProof(proof),
                  let index = snapshot.records.firstIndex(where: { $0.id == expected.id }),
                  snapshot.records[index] == expected else {
                throw UpdatePersistentFinalizationError.invalidRecord
            }
            let oldSnapshot = snapshot
            snapshot.records[index].proof = proof
            guard (try? validateRecordSemantics(snapshot.records[index])) != nil else {
                throw UpdatePersistentFinalizationError.invalidRecord
            }
            snapshot = try writeJournal(snapshot.records, replacing: oldSnapshot)
            guard snapshot.records[index].id == expected.id,
                  snapshot.records[index].state == .prepared,
                  snapshot.records[index].proof == proof else {
                throw UpdatePersistentFinalizationError.malformedJournal
            }
            return snapshot.records[index]
        }
    }

    func compactDeleted(
        recordID: UUID,
        compactSource: () throws -> Bool
    ) throws {
        try operationLock.withLock {
            var snapshot = try loadJournal()
            guard let index = snapshot.records.firstIndex(where: { $0.id == recordID }),
                  snapshot.records[index].state == .deleted,
                  try compactSource() else {
                throw UpdatePersistentFinalizationError.invalidRecord
            }
            // The source CAS may have suspended neither this process lock nor the
            // coordinator gate, but the finalization journal itself is still
            // compared byte-state + inode before outcome compaction.
            guard try loadJournal() == snapshot else {
                throw UpdatePersistentFinalizationError.malformedJournal
            }
            let deletedSnapshot = snapshot
            snapshot.records.remove(at: index)
            _ = try writeJournal(snapshot.records, replacing: deletedSnapshot)
        }
    }
}

private extension UpdatePersistentFinalizationStore {
    static func validComponent(_ value: String) -> Bool {
        !value.isEmpty
            && value != "."
            && value != ".."
            && !value.contains("/")
            && !value.contains("\0")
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

    func normalizedSources(
        _ sources: [UpdateFinalizationSource]
    ) throws -> [UpdateFinalizationSource] {
        let sorted = try sources.map { source in
            (try sourceSortKey(source), source)
        }.sorted { $0.0 < $1.0 }
        var keys: Set<String> = []
        return sorted.compactMap { key, source in
            keys.insert(key).inserted ? source : nil
        }
    }

    func sourceSortKey(_ source: UpdateFinalizationSource) throws -> String {
        switch source {
        case .manifestQuarantine(let lockRelativeName, let recordKey):
            "0:\(lockRelativeName):\(recordKey)"
        case .manifestRetiredLock(let lockRelativeName, let recordKey):
            "1:\(lockRelativeName):\(recordKey)"
        case .candidateJournalOwned(let recordKey):
            "2:\(recordKey)"
        case .lockRetirementJournal(let recordKey):
            "3:\(recordKey)"
        case .legacyJournal(let recordKey):
            "4:\(recordKey)"
        case .canonicalLock(let lockRelativeName):
            "5:\(lockRelativeName)"
        }
    }

    func openTopParent(_ parent: UpdateFinalizationParent) throws -> OpenedParent {
        switch parent {
        case .updatesRoot:
            let duplicate = Darwin.fcntl(rootDescriptor, F_DUPFD_CLOEXEC, 0)
            guard duplicate >= 0 else {
                throw UpdatePersistentFinalizationError.filesystem(root, errno)
            }
            return OpenedParent(descriptor: duplicate, identity: rootIdentity)
        case .trash:
            let descriptor = ".Trash".withCString {
                Darwin.openat(
                    rootDescriptor,
                    $0,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
                )
            }
            guard descriptor >= 0 else {
                throw UpdatePersistentFinalizationError.filesystem(
                    root.appendingPathComponent(".Trash"),
                    errno
                )
            }
            do {
                let descriptorIdentity = try identity(of: descriptor)
                guard case .present(let pathInfo) = try entryStatus(
                    named: ".Trash",
                    in: rootDescriptor
                ), FileIdentity(pathInfo) == descriptorIdentity,
                (pathInfo.st_mode & S_IFMT) == S_IFDIR else {
                    throw UpdatePersistentFinalizationError.staleGateOrRoot
                }
                return OpenedParent(
                    descriptor: descriptor,
                    identity: descriptorIdentity
                )
            } catch {
                _ = Darwin.close(descriptor)
                throw error
            }
        }
    }

    func revalidateRootAndGate(
        topParent: (UpdateFinalizationParent, OpenedParent)?
    ) throws {
        guard validateGate() else {
            throw UpdatePersistentFinalizationError.staleGateOrRoot
        }
        let pathDescriptor = root.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard pathDescriptor >= 0 else {
            throw UpdatePersistentFinalizationError.staleGateOrRoot
        }
        defer { _ = Darwin.close(pathDescriptor) }
        guard try identity(of: pathDescriptor) == rootIdentity else {
            throw UpdatePersistentFinalizationError.staleGateOrRoot
        }
        if let (parent, opened) = topParent {
            switch parent {
            case .updatesRoot:
                guard try identity(of: opened.descriptor) == rootIdentity else {
                    throw UpdatePersistentFinalizationError.staleGateOrRoot
                }
            case .trash:
                guard try identity(of: opened.descriptor) == opened.identity,
                      case .present(let info) = try entryStatus(
                        named: ".Trash",
                        in: rootDescriptor
                      ), FileIdentity(info) == opened.identity,
                      (info.st_mode & S_IFMT) == S_IFDIR else {
                    throw UpdatePersistentFinalizationError.staleGateOrRoot
                }
            }
        }
    }

    func deleteEntry(
        named name: String,
        relativePath: String,
        in parentDescriptor: Int32,
        expected: FileIdentity,
        topParent: (UpdateFinalizationParent, OpenedParent),
        directoryBindings: [DirectoryBinding],
        isTopLevel: Bool
    ) throws {
        guard case .present(let initialInfo) = try entryStatus(
            named: name,
            in: parentDescriptor
        ), FileIdentity(initialInfo) == expected else {
            throw UpdatePersistentFinalizationError.identityMismatch
        }
        let kind = initialInfo.st_mode & S_IFMT
        var currentDirectoryBinding: DirectoryBinding?
        if kind == S_IFDIR {
            let childDescriptor = name.withCString {
                Darwin.openat(
                    parentDescriptor,
                    $0,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
                )
            }
            guard childDescriptor >= 0 else {
                throw UpdatePersistentFinalizationError.filesystem(
                    root.appendingPathComponent(relativePath),
                    errno
                )
            }
            defer { _ = Darwin.close(childDescriptor) }
            guard try identity(of: childDescriptor) == expected else {
                throw UpdatePersistentFinalizationError.identityMismatch
            }
            let binding = DirectoryBinding(
                parentDescriptor: parentDescriptor,
                name: name,
                descriptor: childDescriptor,
                identity: expected
            )
            currentDirectoryBinding = binding
            for child in try directChildren(of: childDescriptor) {
                guard case .present(let childInfo) = try entryStatus(
                    named: child,
                    in: childDescriptor
                ) else {
                    throw UpdatePersistentFinalizationError.identityMismatch
                }
                let childPath = isTopLevel ? child : "\(relativePath)/\(child)"
                try deleteEntry(
                    named: child,
                    relativePath: childPath,
                    in: childDescriptor,
                    expected: FileIdentity(childInfo),
                    topParent: topParent,
                    directoryBindings: directoryBindings + [binding],
                    isTopLevel: false
                )
            }
        }

        try observe(.beforeEntryMutation(relativePath))
        let mutationBindings = currentDirectoryBinding.map {
            directoryBindings + [$0]
        } ?? directoryBindings
        try revalidateNamespaceBindings(
            mutationBindings,
            topParent: topParent
        )
        guard case .present(let currentInfo) = try entryStatus(
            named: name,
            in: parentDescriptor
        ), FileIdentity(currentInfo) == expected,
              (currentInfo.st_mode & S_IFMT) == kind else {
            throw UpdatePersistentFinalizationError.identityMismatch
        }
        let flags = kind == S_IFDIR ? AT_REMOVEDIR : 0
        guard name.withCString({ Darwin.unlinkat(parentDescriptor, $0, flags) }) == 0 else {
            throw UpdatePersistentFinalizationError.filesystem(
                root.appendingPathComponent(relativePath),
                errno
            )
        }
        guard Darwin.fsync(parentDescriptor) == 0 else {
            throw UpdatePersistentFinalizationError.filesystem(root, errno)
        }
        try revalidateNamespaceBindings(
            currentDirectoryBinding == nil ? mutationBindings : directoryBindings,
            topParent: topParent
        )
        guard case .missing = try entryStatus(named: name, in: parentDescriptor) else {
            throw UpdatePersistentFinalizationError.identityMismatch
        }
        try observe(.afterEntryMutation(relativePath))
    }

    func revalidateNamespaceBindings(
        _ bindings: [DirectoryBinding],
        topParent: (UpdateFinalizationParent, OpenedParent)
    ) throws {
        try revalidateRootAndGate(topParent: topParent)
        for binding in bindings {
            guard case .present(let pathInfo) = try entryStatus(
                named: binding.name,
                in: binding.parentDescriptor
            ), FileIdentity(pathInfo) == binding.identity,
                  (pathInfo.st_mode & S_IFMT) == S_IFDIR else {
                throw UpdatePersistentFinalizationError.staleGateOrRoot
            }
            let pathDescriptor = binding.name.withCString {
                Darwin.openat(
                    binding.parentDescriptor,
                    $0,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
                )
            }
            guard pathDescriptor >= 0 else {
                throw UpdatePersistentFinalizationError.staleGateOrRoot
            }
            defer { _ = Darwin.close(pathDescriptor) }
            guard try identity(of: pathDescriptor) == binding.identity,
                  try identity(of: binding.descriptor) == binding.identity else {
                throw UpdatePersistentFinalizationError.staleGateOrRoot
            }
        }
    }

    func directChildren(of directoryDescriptor: Int32) throws -> [String] {
        let duplicate = Darwin.fcntl(directoryDescriptor, F_DUPFD_CLOEXEC, 0)
        guard duplicate >= 0 else {
            throw UpdatePersistentFinalizationError.filesystem(root, errno)
        }
        guard let directory = Darwin.fdopendir(duplicate) else {
            let code = errno
            _ = Darwin.close(duplicate)
            throw UpdatePersistentFinalizationError.filesystem(root, code)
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
        guard errno == 0 else {
            throw UpdatePersistentFinalizationError.filesystem(root, errno)
        }
        return names
    }

    func entryStatus(named name: String, in directory: Int32) throws -> EntryStatus {
        var info = stat()
        let result = name.withCString {
            Darwin.fstatat(directory, $0, &info, AT_SYMLINK_NOFOLLOW)
        }
        if result == 0 { return .present(info) }
        if errno == ENOENT { return .missing }
        throw UpdatePersistentFinalizationError.filesystem(root, errno)
    }

    func identity(of descriptor: Int32) throws -> FileIdentity {
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0 else {
            throw UpdatePersistentFinalizationError.filesystem(root, errno)
        }
        return FileIdentity(info)
    }

    func loadJournal() throws -> JournalSnapshot {
        let descriptor = journalName.withCString {
            Darwin.openat(rootDescriptor, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            if errno == ENOENT { return JournalSnapshot(records: [], identity: nil) }
            throw UpdatePersistentFinalizationError.malformedJournal
        }
        defer { _ = Darwin.close(descriptor) }
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG else {
            throw UpdatePersistentFinalizationError.malformedJournal
        }
        let descriptorIdentity = FileIdentity(info)
        guard case .present(let pathInfo) = try entryStatus(
            named: journalName,
            in: rootDescriptor
        ), FileIdentity(pathInfo) == descriptorIdentity,
              (pathInfo.st_mode & S_IFMT) == S_IFREG else {
            throw UpdatePersistentFinalizationError.malformedJournal
        }
        let data = try readAll(from: descriptor)
        guard case .present(let finalInfo) = try entryStatus(
            named: journalName,
            in: rootDescriptor
        ), FileIdentity(finalInfo) == descriptorIdentity else {
            throw UpdatePersistentFinalizationError.malformedJournal
        }
        let journal: UpdateFinalizationJournal
        do {
            try validateStrictJournalSchema(data)
            journal = try JSONDecoder().decode(UpdateFinalizationJournal.self, from: data)
        } catch {
            throw UpdatePersistentFinalizationError.malformedJournal
        }
        try validateRecords(journal.records)
        return JournalSnapshot(records: journal.records, identity: descriptorIdentity)
    }

    func writeJournal(
        _ records: [UpdateFinalizationRecord],
        replacing expected: JournalSnapshot
    ) throws -> JournalSnapshot {
        try validateRecords(records)
        guard try loadJournal() == expected else {
            throw UpdatePersistentFinalizationError.malformedJournal
        }
        try revalidateRootAndGate(topParent: nil)
        guard case .missing = try entryStatus(
            named: temporaryJournalName,
            in: rootDescriptor
        ) else {
            throw UpdatePersistentFinalizationError.malformedJournal
        }
        let descriptor = temporaryJournalName.withCString {
            Darwin.openat(
                rootDescriptor,
                $0,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                S_IRUSR | S_IWUSR
            )
        }
        guard descriptor >= 0 else {
            throw UpdatePersistentFinalizationError.filesystem(root, errno)
        }
        let temporaryIdentity = try identity(of: descriptor)
        do {
            try writeAll(
                JSONEncoder().encode(UpdateFinalizationJournal(records: records)),
                to: descriptor
            )
            guard Darwin.fsync(descriptor) == 0 else {
                throw UpdatePersistentFinalizationError.filesystem(root, errno)
            }
            try observe(.journalFileSynced)
        } catch {
            _ = Darwin.close(descriptor)
            try? removeTemporaryJournal(ifIdentity: temporaryIdentity)
            throw error
        }
        _ = Darwin.close(descriptor)
        guard try loadJournal() == expected,
              case .present(let temporaryInfo) = try entryStatus(
                named: temporaryJournalName,
                in: rootDescriptor
              ), FileIdentity(temporaryInfo) == temporaryIdentity else {
            throw UpdatePersistentFinalizationError.malformedJournal
        }
        try revalidateRootAndGate(topParent: nil)
        guard temporaryJournalName.withCString({ source in
            journalName.withCString { destination in
                Darwin.renameat(rootDescriptor, source, rootDescriptor, destination)
            }
        }) == 0 else {
            throw UpdatePersistentFinalizationError.filesystem(root, errno)
        }
        guard Darwin.fsync(rootDescriptor) == 0 else {
            throw UpdatePersistentFinalizationError.filesystem(root, errno)
        }
        try revalidateRootAndGate(topParent: nil)
        guard case .present(let publishedInfo) = try entryStatus(
            named: journalName,
            in: rootDescriptor
        ), FileIdentity(publishedInfo) == temporaryIdentity else {
            throw UpdatePersistentFinalizationError.malformedJournal
        }
        return JournalSnapshot(records: records, identity: temporaryIdentity)
    }

    func removeTemporaryJournal(ifIdentity expected: FileIdentity) throws {
        guard case .present(let info) = try entryStatus(
            named: temporaryJournalName,
            in: rootDescriptor
        ), FileIdentity(info) == expected else { return }
        try revalidateRootAndGate(topParent: nil)
        guard temporaryJournalName.withCString({
            Darwin.unlinkat(rootDescriptor, $0, 0)
        }) == 0,
        Darwin.fsync(rootDescriptor) == 0 else {
            throw UpdatePersistentFinalizationError.filesystem(root, errno)
        }
        try revalidateRootAndGate(topParent: nil)
    }

    func validateRecords(_ records: [UpdateFinalizationRecord]) throws {
        var ids: Set<UUID> = []
        var sources: Set<String> = []
        for record in records {
            guard ids.insert(record.id).inserted else {
                throw UpdatePersistentFinalizationError.malformedJournal
            }
            try validateRecordSemantics(record)
            for source in record.sources {
                let sourceKey = try sourceKey(source)
                guard sources.insert(sourceKey).inserted else {
                    throw UpdatePersistentFinalizationError.malformedJournal
                }
            }
        }
        try validateRetiredSourceGraph(records)
    }

    func validateRecordSemantics(_ record: UpdateFinalizationRecord) throws {
        let proof = record.proof
        let hasCompletedTransaction = proof.completedInstallTransactionID != nil
        let hasCompletedVersion = proof.completedInstallTargetVersion != nil
        let hasCompletedToken = proof.completedInstallHandoffToken != nil
        let hasCompletedArtifact = proof.completedInstallCurrentArtifactRecord != nil
        let hasCanonicalTransaction = proof.canonicalRecoveryTransactionID != nil
        let hasCanonicalIdentity = proof.canonicalRecoveryLockIdentity != nil
        guard Self.validComponent(record.relativeName),
              record.identity.device != 0,
              record.identity.inode != 0,
              !record.sources.isEmpty,
              proof.currentInstance.pid > 0,
              proof.currentInstance.startSeconds > 0,
              proof.currentInstance.startMicroseconds < 1_000_000,
              proof.checkedAt.timeIntervalSinceReferenceDate.isFinite,
              hasCompletedTransaction == hasCompletedVersion,
              !hasCompletedToken
                || (hasCompletedTransaction && hasCompletedVersion && hasCompletedArtifact),
              hasCanonicalTransaction == hasCanonicalIdentity,
              (proof.canonicalRecoveryLockIdentity.map {
                $0.device != 0 && $0.inode != 0
              } ?? true),
              proof.completedInstallTargetVersion.map(
                UpdateSemanticVersion.isValidNumericDotVersion
              ) ?? true,
              (proof.completedInstallCurrentArtifactRecord.map {
                Self.canonicalUUID($0.originalRelativeName)
                    && Self.canonicalUUID($0.quarantineRelativeName)
                    && $0.device != 0
                    && $0.inode != 0
                    && proof.completedInstallTransactionID != nil
                    && $0.originalRelativeName
                        == proof.completedInstallTransactionID?.uuidString
              } ?? true) else {
            throw UpdatePersistentFinalizationError.malformedJournal
        }

        switch record.sources[0] {
        case .manifestQuarantine:
            guard record.kind == .artifactQuarantine,
                  record.parent == .trash,
                  Self.canonicalUUID(record.relativeName) else {
                throw UpdatePersistentFinalizationError.malformedJournal
            }
            var recordKey: String?
            for source in record.sources {
                guard case .manifestQuarantine(let lockRelativeName, let sourceKey) = source,
                      Self.canonicalLockOrCandidate(lockRelativeName),
                      Self.canonicalUUID(sourceKey),
                      recordKey == nil || recordKey == sourceKey else {
                    throw UpdatePersistentFinalizationError.malformedJournal
                }
                recordKey = sourceKey
            }
        case .manifestRetiredLock:
            guard record.kind == .retiredLock,
                  record.parent == .updatesRoot,
                  Self.canonicalCandidate(record.relativeName) else {
                throw UpdatePersistentFinalizationError.malformedJournal
            }
            var canonicalSources = 0
            for source in record.sources {
                guard case .manifestRetiredLock(let lockRelativeName, let recordKey) = source,
                      Self.canonicalLockOrCandidate(lockRelativeName),
                      recordKey == record.relativeName,
                      lockRelativeName == ".transaction-lock"
                        || lockRelativeName != record.relativeName else {
                    throw UpdatePersistentFinalizationError.malformedJournal
                }
                if lockRelativeName == ".transaction-lock" { canonicalSources += 1 }
            }
            guard canonicalSources == 1 else {
                throw UpdatePersistentFinalizationError.malformedJournal
            }
        case .candidateJournalOwned:
            guard record.sources.count == 1,
                  record.kind == .ownedCandidate,
                  record.parent == .updatesRoot,
                  Self.canonicalCandidate(record.relativeName),
                  case .candidateJournalOwned(let recordKey) = record.sources[0],
                  recordKey == record.relativeName else {
                throw UpdatePersistentFinalizationError.malformedJournal
            }
        case .lockRetirementJournal:
            guard record.sources.count == 1,
                  record.kind == .installedRetiredLock,
                  record.parent == .updatesRoot,
                  case .lockRetirementJournal(let recordKey) = record.sources[0],
                  Self.canonicalRetiredLock(recordKey),
                  record.relativeName == ".transaction-lock"
                    || record.relativeName == recordKey else {
                throw UpdatePersistentFinalizationError.malformedJournal
            }
        case .legacyJournal:
            guard record.sources.count == 1,
                  record.kind == .legacyQuarantine,
                  record.parent == .trash,
                  Self.canonicalUUID(record.relativeName),
                  case .legacyJournal(let recordKey) = record.sources[0],
                  Self.canonicalUUID(recordKey) else {
                throw UpdatePersistentFinalizationError.malformedJournal
            }
        case .canonicalLock:
            guard record.sources.count == 1,
                  record.kind == .retiredLock,
                  record.parent == .updatesRoot,
                  record.relativeName == ".transaction-lock",
                  case .canonicalLock(let lockRelativeName) = record.sources[0],
                  lockRelativeName == ".transaction-lock" else {
                throw UpdatePersistentFinalizationError.malformedJournal
            }
        }
    }

    func validateRetiredSourceGraph(_ records: [UpdateFinalizationRecord]) throws {
        let retiredRecords = records.filter { record in
            if case .manifestRetiredLock = record.sources.first { return true }
            return false
        }
        let targetNames = Set(retiredRecords.map(\.relativeName))
        var edges: [String: [String]] = [:]
        for record in retiredRecords {
            edges[record.relativeName] = record.sources.compactMap { source in
                guard case .manifestRetiredLock(let lockRelativeName, _) = source,
                      lockRelativeName != ".transaction-lock",
                      targetNames.contains(lockRelativeName) else { return nil }
                return lockRelativeName
            }
        }
        var visiting: Set<String> = []
        var visited: Set<String> = []
        func visit(_ name: String) throws {
            if visited.contains(name) { return }
            guard visiting.insert(name).inserted else {
                throw UpdatePersistentFinalizationError.malformedJournal
            }
            for dependency in edges[name] ?? [] { try visit(dependency) }
            visiting.remove(name)
            visited.insert(name)
        }
        for name in targetNames.sorted() { try visit(name) }
    }

    static func canonicalUUID(_ value: String) -> Bool {
        UUID(uuidString: value)?.uuidString == value
    }

    static func canonicalCandidate(_ value: String) -> Bool {
        let prefix = ".transaction-candidate-"
        return value.hasPrefix(prefix)
            && canonicalUUID(String(value.dropFirst(prefix.count)))
    }

    static func canonicalRetiredLock(_ value: String) -> Bool {
        let prefix = ".transaction-retired-"
        return value.hasPrefix(prefix)
            && canonicalUUID(String(value.dropFirst(prefix.count)))
    }

    static func canonicalLockOrCandidate(_ value: String) -> Bool {
        value == ".transaction-lock" || canonicalCandidate(value)
    }

    func validateStrictJournalSchema(_ data: Data) throws {
        guard let journal = try JSONSerialization.jsonObject(with: data)
                as? [String: Any] else {
            throw StrictSchemaError.invalidShape
        }
        try requireExactKeys(journal, allowed: ["records"])
        guard let records = journal["records"] as? [Any] else {
            throw StrictSchemaError.invalidShape
        }
        for value in records {
            guard let record = value as? [String: Any] else {
                throw StrictSchemaError.invalidShape
            }
            try requireExactKeys(
                record,
                allowed: [
                    "id",
                    "kind",
                    "parent",
                    "relativeName",
                    "identity",
                    "sources",
                    "proof",
                    "state",
                ]
            )
            guard let identity = record["identity"] as? [String: Any],
                  let proof = record["proof"] as? [String: Any],
                  let currentInstance = proof["currentInstance"] as? [String: Any],
                  let sources = record["sources"] as? [Any] else {
                throw StrictSchemaError.invalidShape
            }
            try requireExactKeys(identity, allowed: ["device", "inode"])
            try requireExactKeys(
                proof,
                allowed: [
                    "currentInstance",
                    "checkedAt",
                    "completedInstallTransactionID",
                    "completedInstallTargetVersion",
                    "completedInstallHandoffToken",
                    "completedInstallCurrentArtifactRecord",
                    "canonicalRecoveryTransactionID",
                    "canonicalRecoveryLockIdentity",
                ]
            )
            try requireExactKeys(
                currentInstance,
                allowed: ["pid", "startSeconds", "startMicroseconds"]
            )
            if let canonicalIdentity = proof["canonicalRecoveryLockIdentity"] {
                guard let canonicalIdentity = canonicalIdentity as? [String: Any] else {
                    throw StrictSchemaError.invalidShape
                }
                try requireExactKeys(canonicalIdentity, allowed: ["device", "inode"])
            }
            if let currentArtifact = proof["completedInstallCurrentArtifactRecord"] {
                guard let currentArtifact = currentArtifact as? [String: Any] else {
                    throw StrictSchemaError.invalidShape
                }
                try requireExactKeys(
                    currentArtifact,
                    allowed: ["originalRelativeName", "quarantineRelativeName", "device", "inode"]
                )
            }
            for sourceValue in sources {
                guard let source = sourceValue as? [String: Any],
                      source.count == 1,
                      let caseName = source.keys.first,
                      let payload = source[caseName] as? [String: Any] else {
                    throw StrictSchemaError.invalidShape
                }
                switch caseName {
                case "manifestQuarantine", "manifestRetiredLock":
                    try requireExactKeys(
                        payload,
                        allowed: ["lockRelativeName", "recordKey"]
                    )
                case "candidateJournalOwned", "lockRetirementJournal", "legacyJournal":
                    try requireExactKeys(payload, allowed: ["recordKey"])
                case "canonicalLock":
                    try requireExactKeys(payload, allowed: ["lockRelativeName"])
                default:
                    throw StrictSchemaError.invalidShape
                }
            }
        }
    }

    func requireExactKeys(
        _ object: [String: Any],
        allowed: Set<String>
    ) throws {
        guard Set(object.keys).isSubset(of: allowed) else {
            throw StrictSchemaError.invalidShape
        }
    }

    func sourceKey(_ source: UpdateFinalizationSource) throws -> String {
        let data = try JSONEncoder().encode(source)
        return data.base64EncodedString()
    }

    func readAll(from descriptor: Int32) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count == 0 { return data }
            if count < 0 {
                if errno == EINTR { continue }
                throw UpdatePersistentFinalizationError.filesystem(root, errno)
            }
            data.append(buffer, count: count)
        }
    }

    func writeAll(_ data: Data, to descriptor: Int32) throws {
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
                    throw UpdatePersistentFinalizationError.filesystem(root, errno)
                }
                guard count > 0 else {
                    throw UpdatePersistentFinalizationError.filesystem(root, EIO)
                }
                offset += count
            }
        }
    }
}
