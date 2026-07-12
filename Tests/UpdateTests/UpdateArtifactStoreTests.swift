import Darwin
import XCTest
@testable import Nusto

final class UpdateArtifactStoreTests: XCTestCase {
    func testContainsOnlyCanonicalDescendants() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = UpdateArtifactStore(root: root)

        XCTAssertTrue(store.contains(root.appendingPathComponent("child")))
        XCTAssertFalse(store.contains(root))
        XCTAssertFalse(store.contains(root.appendingPathComponent("../outside")))
        XCTAssertFalse(store.contains(URL(fileURLWithPath: root.path + "-sibling/child")))
    }

    func testContainsRejectsSymlinkEscape() throws {
        let parent = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appendingPathComponent("Updates", isDirectory: true)
        let outside = parent.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        let store = UpdateArtifactStore(root: root)

        XCTAssertFalse(store.contains(link.appendingPathComponent("artifact")))
    }

    func testAllocateCreatesAndRecordsOnlyExactTopLevelTransactionRoot() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = UpdateArtifactStore(root: root)
        let transactionID = UUID(uuidString: "D62AD79F-E74D-4A4F-9B30-67F359423A2C")!

        let allocated = try store.allocate(transactionID: transactionID)

        XCTAssertEqual(allocated, root.appendingPathComponent(transactionID.uuidString, isDirectory: true))
        var isDirectory = ObjCBool(false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: allocated.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
        XCTAssertEqual(try store.allocate(transactionID: transactionID), allocated)
    }

    func testAllocateRejectsExistingSymlinkOrFile() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: outside) }
        let store = UpdateArtifactStore(root: root)
        let symlinkID = UUID()
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent(symlinkID.uuidString),
            withDestinationURL: outside
        )

        XCTAssertThrowsError(try store.allocate(transactionID: symlinkID))

        let fileID = UUID()
        XCTAssertTrue(FileManager.default.createFile(
            atPath: root.appendingPathComponent(fileID.uuidString).path,
            contents: Data("not a directory".utf8)
        ))
        XCTAssertThrowsError(try store.allocate(transactionID: fileID))
    }

    func testRemoveOwnedArtifactsQuarantinesThenDeletesAllocatedRoot() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = UpdateArtifactStore(root: root)
        let allocated = try store.allocate(transactionID: UUID())
        try Data("archive".utf8).write(to: allocated.appendingPathComponent("update.zip"))

        try store.removeOwnedArtifacts([allocated])

        XCTAssertFalse(FileManager.default.fileExists(atPath: allocated.path))
        let trash = root.appendingPathComponent(".Trash", isDirectory: true)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trash.path), [])
    }

    func testRemoveRejectsRootChildExternalUnallocatedAndDuplicateAliasesWithoutMutation() throws {
        let parent = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appendingPathComponent("Updates", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let store = UpdateArtifactStore(root: root)
        let allocated = try store.allocate(transactionID: UUID())
        let marker = allocated.appendingPathComponent("marker")
        try Data().write(to: marker)
        let unallocated = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: unallocated, withIntermediateDirectories: false)

        let rejected: [[URL]] = [
            [root],
            [allocated.appendingPathComponent("child")],
            [parent.appendingPathComponent("outside")],
            [unallocated],
            [allocated, root.appendingPathComponent("alias/../\(allocated.lastPathComponent)")],
            [root.appendingPathComponent("alias/../\(allocated.lastPathComponent)")]
        ]

        for candidates in rejected {
            XCTAssertThrowsError(try store.removeOwnedArtifacts(candidates), "accepted \(candidates)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: unallocated.path))
        }
    }

    func testRemovePrevalidatesEveryEntryBeforeAnyRename() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: outside) }
        let store = UpdateArtifactStore(root: root)
        let first = try store.allocate(transactionID: UUID())
        let second = try store.allocate(transactionID: UUID())
        try FileManager.default.removeItem(at: second)
        let outsideMarker = outside.appendingPathComponent("keep")
        try Data().write(to: outsideMarker)
        try FileManager.default.createSymbolicLink(at: second, withDestinationURL: outside)

        XCTAssertThrowsError(try store.removeOwnedArtifacts([first, second]))

        var isDirectory = ObjCBool(false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideMarker.path))
    }

    func testRemoveRollsBackEarlierRenameWhenLaterRenameFails() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var renameCount = 0
        let store = UpdateArtifactStore(root: root) { source, destination in
            renameCount += 1
            if renameCount == 2 {
                throw POSIXError(.EXDEV)
            }
            try UpdateArtifactStore.renameAtomically(from: source, to: destination)
        }
        let first = try store.allocate(transactionID: UUID())
        let second = try store.allocate(transactionID: UUID())

        XCTAssertThrowsError(try store.removeOwnedArtifacts([first, second]))

        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
    }

    func testRemovePreservesQuarantineWhenRollbackAlsoFails() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var renameCount = 0
        let store = UpdateArtifactStore(root: root) { source, destination in
            renameCount += 1
            if renameCount == 2 {
                throw POSIXError(.EXDEV)
            }
            if renameCount == 3 {
                throw POSIXError(.EIO)
            }
            try UpdateArtifactStore.renameAtomically(from: source, to: destination)
        }
        let first = try store.allocate(transactionID: UUID())
        let second = try store.allocate(transactionID: UUID())

        XCTAssertThrowsError(try store.removeOwnedArtifacts([first, second]))

        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        let trash = root.appendingPathComponent(".Trash", isDirectory: true)
        let quarantineNames = try FileManager.default.contentsOfDirectory(atPath: trash.path)
        XCTAssertEqual(quarantineNames.count, 1)
        let quarantineName = try XCTUnwrap(quarantineNames.first)
        let quarantinedFirst = trash
            .appendingPathComponent(quarantineName, isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: quarantinedFirst.path))
    }

    func testAtomicRenameNeverOverwritesExistingEntry() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let sourceMarker = source.appendingPathComponent("source-marker")
        try Data().write(to: sourceMarker)

        XCTAssertThrowsError(try UpdateArtifactStore.renameAtomically(from: source, to: destination))

        XCTAssertTrue(FileManager.default.fileExists(atPath: sourceMarker.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
    }

    func testManifestAndProcessIdentityHaveStableCodableRoundTrip() throws {
        let identity = UpdateProcessIdentity(pid: 42, startSeconds: 123, startMicroseconds: 456)
        let manifest = UpdateTransactionManifest(
            transactionID: UUID(uuidString: "D62AD79F-E74D-4A4F-9B30-67F359423A2C")!,
            owner: identity,
            targetVersion: "2.0.0",
            expectedSHA256: "abc123",
            phase: .verifying,
            downloadRoot: URL(fileURLWithPath: "/updates/tx/download"),
            archiveURL: URL(fileURLWithPath: "/updates/tx/download/update.zip"),
            stagingRoot: URL(fileURLWithPath: "/updates/tx/staging"),
            installerScriptURL: URL(fileURLWithPath: "/updates/tx/install.zsh"),
            startedAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 200)
        )

        let data = try JSONEncoder().encode(manifest)
        XCTAssertEqual(try JSONDecoder().decode(UpdateTransactionManifest.self, from: data), manifest)
        XCTAssertEqual(UpdateTransactionPhase.allCases.map(\.rawValue), [
            "downloading", "verifying", "staging", "ready", "installing", "failed"
        ])
    }

    func testProcessIdentityReadsKernelStartTime() throws {
        let identity = try XCTUnwrap(UpdateProcessIdentity.lookup(pid: getpid()))

        XCTAssertEqual(identity.pid, getpid())
        XCTAssertGreaterThan(identity.startSeconds, 0)
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: -1))
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-update-artifact-store-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url.resolvingSymlinksInPath().standardizedFileURL
    }
}
