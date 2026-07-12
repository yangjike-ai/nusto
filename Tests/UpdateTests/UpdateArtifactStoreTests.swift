import Darwin
import XCTest
@testable import Nusto

final class UpdateArtifactStoreTests: XCTestCase {
    func testInitializationSafelyCreatesMissingDesignatedRoot() throws {
        let parent = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appendingPathComponent("Nusto/Updates", isDirectory: true)

        _ = try UpdateArtifactStore(root: root)

        var isDirectory = ObjCBool(false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }

    func testContainsOnlyCanonicalDescendants() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UpdateArtifactStore(root: root)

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

        let store = try UpdateArtifactStore(root: root)

        XCTAssertFalse(store.contains(link.appendingPathComponent("artifact")))
        XCTAssertFalse(store.contains(URL(fileURLWithPath: root.path + "/link/../child")))
    }

    func testContainsRejectsDanglingSymlinkBeforeMissingTail() throws {
        let parent = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appendingPathComponent("Updates", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(
            at: link,
            withDestinationURL: parent.appendingPathComponent("outside-missing")
        )
        let store = try UpdateArtifactStore(root: root)

        XCTAssertFalse(store.contains(link.appendingPathComponent("missing-tail")))
    }

    func testAllocateCreatesAndRecordsOnlyExactTopLevelTransactionRoot() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UpdateArtifactStore(root: root)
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
        let store = try UpdateArtifactStore(root: root)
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

    func testAllocateRejectsPreexistingUUIDDirectoryThatThisStoreDidNotCreate() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let transactionID = UUID()
        let preexisting = root.appendingPathComponent(transactionID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: preexisting, withIntermediateDirectories: false)
        let marker = preexisting.appendingPathComponent("must-survive")
        try Data("unowned".utf8).write(to: marker)
        let store = try UpdateArtifactStore(root: root)

        XCTAssertThrowsError(try store.allocate(transactionID: transactionID))
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }

    func testInitializationRejectsSymlinkedDesignatedRoot() throws {
        let parent = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let outside = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: outside) }
        let root = parent.appendingPathComponent("Updates", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: outside)

        XCTAssertThrowsError(try UpdateArtifactStore(root: root))
    }

    func testInitializationRejectsSymlinkedTrashEntry() throws {
        let parent = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let outside = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: outside) }
        let root = parent.appendingPathComponent("Updates", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent(".Trash"),
            withDestinationURL: outside
        )

        XCTAssertThrowsError(try UpdateArtifactStore(root: root))
    }

    func testRepeatAllocationRejectsSameNameAfterIdentityReplacement() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UpdateArtifactStore(root: root)
        let transactionID = UUID()
        let allocated = try store.allocate(transactionID: transactionID)
        let displaced = root.appendingPathComponent("displaced", isDirectory: true)
        try FileManager.default.moveItem(at: allocated, to: displaced)
        try FileManager.default.createDirectory(at: allocated, withIntermediateDirectories: false)
        let marker = allocated.appendingPathComponent("must-survive")
        try Data("replacement".utf8).write(to: marker)

        XCTAssertThrowsError(try store.allocate(transactionID: transactionID))
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: displaced.path))
    }

    func testQuarantineMovesOwnedRootAndPreservesEveryPayloadKind() throws {
        let parent = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appendingPathComponent("Updates", isDirectory: true)
        let outside = parent.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        let outsideFile = outside.appendingPathComponent("hard-link-source")
        let outsideBytes = Data("outside-must-remain-byte-for-byte".utf8)
        try outsideBytes.write(to: outsideFile)
        let store = try UpdateArtifactStore(root: root)
        let allocated = try store.allocate(transactionID: UUID())
        XCTAssertEqual(try store.quarantineOwnedArtifacts([]), .nothingToQuarantine)
        let regularBytes = Data("archive-payload".utf8)
        try regularBytes.write(to: allocated.appendingPathComponent("update.zip"))
        try FileManager.default.linkItem(
            at: outsideFile,
            to: allocated.appendingPathComponent("hard-link")
        )
        try FileManager.default.createSymbolicLink(
            at: allocated.appendingPathComponent("outside-link"),
            withDestinationURL: outside
        )
        let nested = allocated.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        let nestedBytes = Data("nested-payload".utf8)
        try nestedBytes.write(to: nested.appendingPathComponent("file"))
        let fifo = allocated.appendingPathComponent("special-fifo")
        XCTAssertEqual(fifo.path.withCString { Darwin.mkfifo($0, S_IRUSR | S_IWUSR) }, 0)

        let result = try store.quarantineOwnedArtifacts([allocated])

        XCTAssertEqual(result, .quarantined([allocated]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: allocated.path))
        let quarantine = try onlyQuarantine(in: root)
        XCTAssertEqual(try Data(contentsOf: quarantine.appendingPathComponent("update.zip")), regularBytes)
        XCTAssertEqual(try Data(contentsOf: quarantine.appendingPathComponent("hard-link")), outsideBytes)
        XCTAssertEqual(try Data(contentsOf: outsideFile), outsideBytes)
        XCTAssertTrue(isSymbolicLink(quarantine.appendingPathComponent("outside-link")))
        XCTAssertEqual(try Data(contentsOf: quarantine.appendingPathComponent("nested/file")), nestedBytes)
        XCTAssertTrue(isFIFO(quarantine.appendingPathComponent("special-fifo")))
    }

    func testSourceReplacementAfterPrevalidationIsNeverQuarantined() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var allocated: URL?
        let displaced = root.appendingPathComponent("displaced-owned", isDirectory: true)
        var systemCalls = UpdateArtifactStoreSystemCalls.live
        systemCalls.observe = { event in
            guard case .beforeForwardRename = event, let allocated else { return }
            try FileManager.default.moveItem(at: allocated, to: displaced)
            try FileManager.default.createDirectory(at: allocated, withIntermediateDirectories: false)
            try Data("replacement".utf8).write(to: allocated.appendingPathComponent("must-survive"))
        }
        let store = try UpdateArtifactStore(root: root, systemCalls: systemCalls)
        allocated = try store.allocate(transactionID: UUID())

        XCTAssertThrowsError(try store.quarantineOwnedArtifacts([try XCTUnwrap(allocated)]))

        XCTAssertTrue(FileManager.default.fileExists(
            atPath: try XCTUnwrap(allocated).appendingPathComponent("must-survive").path
        ))
        XCTAssertTrue(FileManager.default.fileExists(atPath: displaced.path))
    }

    func testRootPathReplacementCannotRedirectDescriptorBoundQuarantine() throws {
        let parent = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appendingPathComponent("Updates", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let pinnedRoot = parent.appendingPathComponent("pinned-updates", isDirectory: true)
        var swapped = false
        var systemCalls = UpdateArtifactStoreSystemCalls.live
        systemCalls.observe = { event in
            guard case .beforeForwardRename = event, !swapped else { return }
            swapped = true
            try FileManager.default.moveItem(at: root, to: pinnedRoot)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try Data("replacement-root".utf8).write(to: root.appendingPathComponent("must-survive"))
        }
        let store = try UpdateArtifactStore(root: root, systemCalls: systemCalls)
        let allocated = try store.allocate(transactionID: UUID())
        try Data("owned".utf8).write(to: allocated.appendingPathComponent("owned"))

        XCTAssertEqual(try store.quarantineOwnedArtifacts([allocated]), .quarantined([allocated]))

        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("must-survive").path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: pinnedRoot.appendingPathComponent(allocated.lastPathComponent).path
        ))
    }

    func testTrashPathReplacementCannotRedirectDescriptorBoundQuarantine() throws {
        let parent = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appendingPathComponent("Updates", isDirectory: true)
        let outside = parent.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        let outsideMarker = outside.appendingPathComponent("must-survive")
        try Data("outside".utf8).write(to: outsideMarker)
        let pinnedTrash = root.appendingPathComponent("pinned-trash", isDirectory: true)
        var swapped = false
        var systemCalls = UpdateArtifactStoreSystemCalls.live
        systemCalls.observe = { event in
            guard case .beforeForwardRename = event, !swapped else { return }
            swapped = true
            let trash = root.appendingPathComponent(".Trash", isDirectory: true)
            try FileManager.default.moveItem(at: trash, to: pinnedTrash)
            try FileManager.default.createSymbolicLink(at: trash, withDestinationURL: outside)
        }
        let store = try UpdateArtifactStore(root: root, systemCalls: systemCalls)
        let allocated = try store.allocate(transactionID: UUID())
        try Data("owned".utf8).write(to: allocated.appendingPathComponent("owned"))

        XCTAssertEqual(try store.quarantineOwnedArtifacts([allocated]), .quarantined([allocated]))

        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideMarker.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: pinnedTrash.path).count, 1)
    }

    func testRepeatQuarantineUsesOriginalURLAndPreservesPayload() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UpdateArtifactStore(root: root)
        let allocated = try store.allocate(transactionID: UUID())
        let bytes = Data("owned".utf8)
        try bytes.write(to: allocated.appendingPathComponent("owned"))

        XCTAssertEqual(try store.quarantineOwnedArtifacts([allocated]), .quarantined([allocated]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: allocated.path))
        XCTAssertEqual(
            try store.quarantineOwnedArtifacts([allocated]),
            .quarantined([allocated])
        )
        XCTAssertEqual(try Data(contentsOf: try onlyQuarantine(in: root).appendingPathComponent("owned")), bytes)
    }

    func testQuarantineMultipleArtifactsPreservesBothPayloads() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UpdateArtifactStore(root: root)
        let first = try store.allocate(transactionID: UUID())
        let second = try store.allocate(transactionID: UUID())
        let firstBytes = Data("first".utf8)
        let secondBytes = Data("second".utf8)
        try firstBytes.write(to: first.appendingPathComponent("owned"))
        try secondBytes.write(to: second.appendingPathComponent("owned"))

        XCTAssertEqual(
            try store.quarantineOwnedArtifacts([first, second]),
            .quarantined([first, second])
        )
        let quarantines = try quarantineDirectories(in: root)
        XCTAssertEqual(
            Set(try quarantines.map { try Data(contentsOf: $0.appendingPathComponent("owned")) }),
            Set([firstBytes, secondBytes])
        )
    }

    func testQuarantineIdentityReplacementMakesOriginalURLRetryFailSafe() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UpdateArtifactStore(root: root)
        let allocated = try store.allocate(transactionID: UUID())
        XCTAssertEqual(try store.quarantineOwnedArtifacts([allocated]), .quarantined([allocated]))
        let quarantined = try onlyQuarantine(in: root)
        let trash = root.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.moveItem(
            at: quarantined,
            to: trash.appendingPathComponent("displaced-owned", isDirectory: true)
        )
        try FileManager.default.createDirectory(at: quarantined, withIntermediateDirectories: false)
        let replacementMarker = quarantined.appendingPathComponent("must-survive")
        try Data("replacement".utf8).write(to: replacementMarker)

        XCTAssertThrowsError(try store.quarantineOwnedArtifacts([allocated]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: replacementMarker.path))
    }

    func testQuarantineRejectsRootChildExternalUnallocatedAndDuplicateAliasesWithoutMutation() throws {
        let parent = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appendingPathComponent("Updates", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let store = try UpdateArtifactStore(root: root)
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
            XCTAssertThrowsError(try store.quarantineOwnedArtifacts(candidates), "accepted \(candidates)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: unallocated.path))
        }
    }

    func testQuarantinePrevalidatesEveryEntryBeforeAnyRename() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: outside) }
        let store = try UpdateArtifactStore(root: root)
        let first = try store.allocate(transactionID: UUID())
        let second = try store.allocate(transactionID: UUID())
        try FileManager.default.removeItem(at: second)
        let outsideMarker = outside.appendingPathComponent("keep")
        try Data().write(to: outsideMarker)
        try FileManager.default.createSymbolicLink(at: second, withDestinationURL: outside)

        XCTAssertThrowsError(try store.quarantineOwnedArtifacts([first, second]))

        var isDirectory = ObjCBool(false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideMarker.path))
    }

    func testQuarantineRollsBackEarlierRenameWhenLaterRenameFails() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var renameCount = 0
        var systemCalls = UpdateArtifactStoreSystemCalls.live
        let liveRename = systemCalls.renameAtExclusive
        systemCalls.renameAtExclusive = { sourceDirectory, source, destinationDirectory, destination in
            renameCount += 1
            if renameCount == 2 {
                throw POSIXError(.EXDEV)
            }
            try liveRename(sourceDirectory, source, destinationDirectory, destination)
        }
        let store = try UpdateArtifactStore(root: root, systemCalls: systemCalls)
        let first = try store.allocate(transactionID: UUID())
        let second = try store.allocate(transactionID: UUID())

        XCTAssertThrowsError(try store.quarantineOwnedArtifacts([first, second]))

        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
    }

    func testQuarantinePreservesOwnedLocationWhenRollbackAlsoFails() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var renameCount = 0
        var systemCalls = UpdateArtifactStoreSystemCalls.live
        let liveRename = systemCalls.renameAtExclusive
        systemCalls.renameAtExclusive = { sourceDirectory, source, destinationDirectory, destination in
            renameCount += 1
            if renameCount == 2 {
                throw POSIXError(.EXDEV)
            }
            if renameCount == 3 {
                throw POSIXError(.EIO)
            }
            try liveRename(sourceDirectory, source, destinationDirectory, destination)
        }
        let store = try UpdateArtifactStore(root: root, systemCalls: systemCalls)
        let first = try store.allocate(transactionID: UUID())
        let second = try store.allocate(transactionID: UUID())

        XCTAssertThrowsError(try store.quarantineOwnedArtifacts([first, second]))

        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        let trash = root.appendingPathComponent(".Trash", isDirectory: true)
        let quarantineNames = try FileManager.default.contentsOfDirectory(atPath: trash.path)
        XCTAssertEqual(quarantineNames.count, 1)
        let quarantineName = try XCTUnwrap(quarantineNames.first)
        let quarantinedFirst = trash
            .appendingPathComponent(quarantineName, isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: quarantinedFirst.path))

        XCTAssertEqual(
            try store.quarantineOwnedArtifacts([first, second]),
            .quarantined([first, second])
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trash.path).count, 2)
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

    private func onlyQuarantine(in root: URL) throws -> URL {
        try XCTUnwrap(quarantineDirectories(in: root).only)
    }

    private func quarantineDirectories(in root: URL) throws -> [URL] {
        let trash = root.appendingPathComponent(".Trash", isDirectory: true)
        return try FileManager.default.contentsOfDirectory(
            at: trash,
            includingPropertiesForKeys: nil
        )
    }

    private func isSymbolicLink(_ url: URL) -> Bool {
        var info = stat()
        guard url.path.withCString({ Darwin.lstat($0, &info) }) == 0 else { return false }
        return info.st_mode & S_IFMT == S_IFLNK
    }

    private func isFIFO(_ url: URL) -> Bool {
        var info = stat()
        guard url.path.withCString({ Darwin.lstat($0, &info) }) == 0 else { return false }
        return info.st_mode & S_IFMT == S_IFIFO
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-update-artifact-store-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url.resolvingSymlinksInPath().standardizedFileURL
    }
}

private extension Collection {
    var only: Element? {
        count == 1 ? first : nil
    }
}
