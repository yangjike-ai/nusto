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

final class UpdateArtifactStore {
    typealias AtomicRename = (_ source: URL, _ destination: URL) throws -> Void

    let root: URL

    private let fileManager: FileManager
    private let atomicRename: AtomicRename
    private let ownershipLock = NSLock()
    private var allocatedRoots: Set<String> = []

    init(
        root: URL,
        fileManager: FileManager = .default,
        atomicRename: @escaping AtomicRename = UpdateArtifactStore.renameAtomically
    ) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        self.fileManager = fileManager
        self.atomicRename = atomicRename
    }

    func contains(_ url: URL) -> Bool {
        let candidate = canonicalizingExistingAncestors(of: url)
        let rootComponents = root.pathComponents
        let candidateComponents = candidate.pathComponents
        return candidateComponents.count > rootComponents.count
            && candidateComponents.starts(with: rootComponents)
    }

    func allocate(transactionID: UUID) throws -> URL {
        try ownershipLock.withLock {
            try ensureDirectory(root, error: .invalidRoot(root))
            let artifactRoot = root.appendingPathComponent(transactionID.uuidString, isDirectory: true)
            try createDirectoryEntryIfNeeded(artifactRoot)
            guard isDirectoryEntry(artifactRoot),
                  artifactRoot.resolvingSymlinksInPath().standardizedFileURL == artifactRoot,
                  isExactTransactionRoot(artifactRoot) else {
                throw UpdateArtifactStoreError.invalidArtifact(artifactRoot)
            }
            allocatedRoots.insert(artifactRoot.path)
            return artifactRoot
        }
    }

    func removeOwnedArtifacts(_ urls: [URL]) throws {
        try ownershipLock.withLock {
            guard !urls.isEmpty else { return }

            let artifacts = try prevalidatedArtifacts(urls)
            let trashRoot = root.appendingPathComponent(".Trash", isDirectory: true)
            try ensureDirectory(trashRoot, error: .invalidRoot(trashRoot))
            guard contains(trashRoot) else {
                throw UpdateArtifactStoreError.invalidRoot(trashRoot)
            }

            var moved: [(original: URL, quarantined: URL)] = []
            do {
                for artifact in artifacts {
                    let destination = trashRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try atomicRename(artifact, destination)
                    moved.append((artifact, destination))
                    guard isDirectoryEntry(destination) else {
                        throw UpdateArtifactStoreError.invalidArtifact(destination)
                    }
                }
            } catch {
                guard rollback(moved) else {
                    throw UpdateArtifactStoreError.rollbackFailed(trashRoot)
                }
                throw error
            }

            for item in moved {
                try fileManager.removeItem(at: item.quarantined)
            }
            for artifact in artifacts {
                allocatedRoots.remove(artifact.path)
            }
        }
    }

    private func prevalidatedArtifacts(_ urls: [URL]) throws -> [URL] {
        var seen: Set<String> = []
        return try urls.map { supplied in
            guard supplied.path == supplied.standardizedFileURL.path else {
                throw UpdateArtifactStoreError.invalidArtifact(supplied)
            }
            let canonical = supplied.resolvingSymlinksInPath().standardizedFileURL
            guard allocatedRoots.contains(canonical.path) else {
                throw UpdateArtifactStoreError.unownedArtifact(supplied)
            }
            guard seen.insert(canonical.path).inserted else {
                throw UpdateArtifactStoreError.duplicateArtifact(supplied)
            }
            guard canonical == supplied,
                  isExactTransactionRoot(canonical),
                  isDirectoryEntry(supplied) else {
                throw UpdateArtifactStoreError.invalidArtifact(supplied)
            }
            return canonical
        }
    }

    private func isExactTransactionRoot(_ url: URL) -> Bool {
        url.deletingLastPathComponent() == root
            && UUID(uuidString: url.lastPathComponent) != nil
    }

    private func ensureDirectory(_ url: URL, error: UpdateArtifactStoreError) throws {
        if !entryExists(url) {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        }
        guard isDirectoryEntry(url),
              url.resolvingSymlinksInPath().standardizedFileURL == url else {
            throw error
        }
    }

    private func createDirectoryEntryIfNeeded(_ url: URL) throws {
        let result = url.path.withCString { Darwin.mkdir($0, S_IRWXU) }
        if result == 0 { return }
        let code = errno
        guard code == EEXIST else {
            throw UpdateArtifactStoreError.fileOperationFailed(url, code)
        }
    }

    private func entryExists(_ url: URL) -> Bool {
        var info = stat()
        return url.path.withCString { Darwin.lstat($0, &info) } == 0
    }

    private func canonicalizingExistingAncestors(of url: URL) -> URL {
        var existing = url.standardizedFileURL
        var missingComponents: [String] = []
        while !entryExists(existing), existing.path != "/" {
            missingComponents.append(existing.lastPathComponent)
            existing.deleteLastPathComponent()
        }
        var canonical = existing.resolvingSymlinksInPath().standardizedFileURL
        for component in missingComponents.reversed() {
            canonical.appendPathComponent(component)
        }
        return canonical.standardizedFileURL
    }

    private func isDirectoryEntry(_ url: URL) -> Bool {
        var info = stat()
        guard url.path.withCString({ Darwin.lstat($0, &info) }) == 0 else {
            return false
        }
        return info.st_mode & S_IFMT == S_IFDIR
    }

    private func rollback(_ moved: [(original: URL, quarantined: URL)]) -> Bool {
        var restoredAll = true
        for item in moved.reversed() {
            do {
                try atomicRename(item.quarantined, item.original)
            } catch {
                restoredAll = false
            }
        }
        return restoredAll
    }

    static func renameAtomically(from source: URL, to destination: URL) throws {
        guard source.path.withCString({ sourcePath in
            destination.path.withCString { destinationPath in
                Darwin.renamex_np(sourcePath, destinationPath, UInt32(RENAME_EXCL))
            }
        }) == 0 else {
            throw UpdateArtifactStoreError.fileOperationFailed(source, errno)
        }
    }
}
