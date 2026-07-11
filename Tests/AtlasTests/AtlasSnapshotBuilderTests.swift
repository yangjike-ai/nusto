// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
// GNU Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import CryptoKit
import Combine
import XCTest
@testable import Nusto

final class AtlasSnapshotBuilderTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-atlas-builder-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testIncrementalBuildMatchesFreshFullNodesAndEdges() async throws {
        let alpha = directory.appendingPathComponent("alpha.md")
        let beta = directory.appendingPathComponent("beta.md")
        let gamma = directory.appendingPathComponent("gamma.md")
        let similarText = "atlas graph cluster memory shared stable tokens"
        try similarText.write(to: alpha, atomically: true, encoding: .utf8)
        try "[Gamma](gamma.md)\nfirst version".write(to: beta, atomically: true, encoding: .utf8)
        try similarText.write(to: gamma, atomically: true, encoding: .utf8)

        let scope = customScope(directory)
        let scanTime = Date(timeIntervalSince1970: 1_000)
        let incrementalBuilder = AtlasSnapshotBuilder(
            scanner: MemoryScanner(homeDirectory: directory),
            clock: { scanTime }
        )
        let first = try await incrementalBuilder.build(scope: scope, previous: nil)

        try "[Gamma](gamma.md)\nsecond version".write(to: beta, atomically: true, encoding: .utf8)
        let incremental = try await incrementalBuilder.build(scope: scope, previous: first)
        let fresh = try await AtlasSnapshotBuilder(
            scanner: MemoryScanner(homeDirectory: directory),
            clock: { scanTime }
        ).build(scope: scope, previous: nil)

        XCTAssertEqual(incremental.nodes, fresh.nodes)
        XCTAssertEqual(incremental.edges, fresh.edges)
        XCTAssertTrue(incremental.edges.contains { $0.kind == .explicit })
        XCTAssertTrue(incremental.edges.contains { $0.kind == .similarity })
    }

    func testUnchangedFilesReuseParsingReferencesAndEmbeddings() async throws {
        let firstURL = directory.appendingPathComponent("first.md")
        let secondURL = directory.appendingPathComponent("second.md")
        try "[Second](second.md) shared atlas graph tokens".write(
            to: firstURL, atomically: true, encoding: .utf8
        )
        try "shared atlas graph tokens".write(to: secondURL, atomically: true, encoding: .utf8)

        let parser = CountingMemoryFileParser()
        let embedder = CountingEmbeddingPipeline()
        let builder = AtlasSnapshotBuilder(
            scanner: MemoryScanner(homeDirectory: directory),
            embeddingPipeline: embedder,
            parser: parser
        )
        let scope = customScope(directory)
        let first = try await builder.build(scope: scope, previous: nil)
        let firstParseCount = parser.count
        let firstEmbedCount = await embedder.count

        try "shared atlas graph tokens changed".write(
            to: secondURL, atomically: true, encoding: .utf8
        )
        _ = try await builder.build(scope: scope, previous: first)

        XCTAssertEqual(parser.count - firstParseCount, 1)
        let secondEmbedCount = await embedder.count
        XCTAssertEqual(secondEmbedCount - firstEmbedCount, 1)
    }

    func testFingerprintUsesExactSourceBytes() async throws {
        let url = directory.appendingPathComponent("bytes.md")
        let bytes = Data([0x61, 0x0D, 0x0A, 0x62, 0x0A])
        try bytes.write(to: url)
        let snapshot = try await AtlasSnapshotBuilder(
            scanner: MemoryScanner(homeDirectory: directory)
        ).build(scope: customScope(directory), previous: nil)

        XCTAssertEqual(snapshot.fingerprints.values.first, SHA256.hash(data: bytes).hexString)
    }

    func testProductionBuildKeepsFirstDuplicateSectionAndItsReferences() async throws {
        let claude = directory.appendingPathComponent("CLAUDE.md")
        let first = directory.appendingPathComponent("first.md")
        let second = directory.appendingPathComponent("second.md")
        try """
        ## Build
        [First](first.md)
        ## Build
        [Second](second.md)
        """.write(to: claude, atomically: true, encoding: .utf8)
        try "first target".write(to: first, atomically: true, encoding: .utf8)
        try "second target".write(to: second, atomically: true, encoding: .utf8)

        var scope = customScope(directory)
        scope.workspaceCwds = [directory.path]
        scope.enabledSources[.userClaudeMd] = true
        let snapshot = try await AtlasSnapshotBuilder(
            scanner: MemoryScanner(homeDirectory: directory)
        ).build(scope: scope, previous: nil)

        let buildNodes = snapshot.nodes.filter {
            $0.filePath == claude.path && $0.sectionPath == ["Build"]
        }
        let build = try XCTUnwrap(buildNodes.first)
        let firstTarget = try XCTUnwrap(snapshot.nodes.first {
            ($0.filePath as NSString).lastPathComponent == first.lastPathComponent
        })
        let secondTarget = try XCTUnwrap(snapshot.nodes.first {
            ($0.filePath as NSString).lastPathComponent == second.lastPathComponent
        })
        XCTAssertEqual(buildNodes.count, 1)
        XCTAssertEqual(build.content, "[First](first.md)")
        XCTAssertEqual(snapshot.referencesByNode[build.id], ["first.md"])
        XCTAssertTrue(snapshot.edges.contains {
            $0.kind == .explicit && $0.from == build.id && $0.to == firstTarget.id
        })
        XCTAssertFalse(snapshot.edges.contains {
            $0.kind == .explicit && $0.from == build.id && $0.to == secondTarget.id
        })
    }

    func testProductionScannerBuildsSourceRecordFromOneRead() async throws {
        let url = directory.appendingPathComponent("versioned.md")
        try "discovery placeholder".write(to: url, atomically: true, encoding: .utf8)
        let firstVersion = Data("first version\r\n".utf8)
        let secondVersion = Data("second version\n".utf8)
        let loader = SequencedFileDataLoader(versions: [firstVersion, secondVersion])
        let scanner = MemoryScanner(
            homeDirectory: directory,
            fileDataLoader: { url in try loader.load(url) }
        )

        let files = try await scanner.scanFiles(scope: customScope(directory))
        let file = try XCTUnwrap(files.first {
            ($0.filePath as NSString).lastPathComponent == url.lastPathComponent
        })

        XCTAssertEqual(loader.readCount, 1)
        XCTAssertEqual(file.sourceBytes, firstVersion)
        XCTAssertEqual(file.text, String(data: firstVersion, encoding: .utf8))
    }

    func testCompatibilityScannerAcceptsCallerSuppliedNodeAtMissingPath() async throws {
        let missingPath = directory.appendingPathComponent("missing.md").path
        let node = MemoryNode(
            filePath: missingPath,
            displayName: "Synthetic",
            content: "[Target](target.md)",
            source: .customPath,
            projectCwd: "/synthetic",
            modifiedAt: Date(timeIntervalSince1970: 123)
        )
        let embedder = CountingEmbeddingPipeline()
        let builder = AtlasSnapshotBuilder(
            scanner: ClosureMemoryScanner { _ in [node] },
            embeddingPipeline: embedder
        )

        let snapshot = try await builder.build(scope: .defaultsLegacy, previous: nil)

        XCTAssertEqual(snapshot.nodes, [node])
        XCTAssertEqual(snapshot.referencesByNode[node.id], ["target.md"])
        XCTAssertEqual(snapshot.fingerprints, [:])
        let embedCount = await embedder.count
        XCTAssertEqual(embedCount, 1)
    }

    func testCompatibilityScannerRecomputesSameIDWhenSuppliedNodeChanges() async throws {
        let url = directory.appendingPathComponent("compatibility.md")
        try "unchanged disk bytes".write(to: url, atomically: true, encoding: .utf8)
        let id = UUID()
        let firstNode = MemoryNode(
            id: id,
            filePath: url.path,
            displayName: "First",
            content: "plain content",
            source: .customPath,
            projectCwd: "/first",
            modifiedAt: Date(timeIntervalSince1970: 100)
        )
        let secondNode = MemoryNode(
            id: id,
            filePath: url.path,
            displayName: "Second",
            content: "see CLAUDE.md",
            source: .global,
            projectCwd: "/second",
            modifiedAt: Date(timeIntervalSince1970: 200)
        )
        let supplied = SuppliedNodeScanner(first: [firstNode], second: [secondNode])
        let embedder = CountingEmbeddingPipeline()
        let builder = AtlasSnapshotBuilder(scanner: supplied, embeddingPipeline: embedder)
        let first = try await builder.build(scope: .defaultsLegacy, previous: nil)

        let second = try await builder.build(scope: .defaultsLegacy, previous: first)

        XCTAssertEqual(second.nodes, [secondNode])
        XCTAssertEqual(second.referencesByNode[id], ["CLAUDE.md", "CLAUDE.md"])
        XCTAssertEqual(second.fingerprints, [:])
        let embedCount = await embedder.count
        XCTAssertEqual(embedCount, 2)
    }

    func testTouchWithoutByteChangeMatchesFreshBuildAtSameScanTime() async throws {
        let defaultLayout = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/nusto/atlas-layout.json")
        let before = fileSignature(defaultLayout)
        let url = directory.appendingPathComponent("touched.md")
        let bytes = Data("stable bytes\r\n".utf8)
        try bytes.write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 10)],
            ofItemAtPath: url.path
        )
        let scanTime = Date(timeIntervalSince1970: 1_000)
        let scope = customScope(directory)
        let builder = AtlasSnapshotBuilder(
            scanner: MemoryScanner(homeDirectory: directory),
            clock: { scanTime }
        )
        let first = try await builder.build(scope: scope, previous: nil)

        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 20)],
            ofItemAtPath: url.path
        )
        let incremental = try await builder.build(scope: scope, previous: first)
        let fresh = try await AtlasSnapshotBuilder(
            scanner: MemoryScanner(homeDirectory: directory),
            clock: { scanTime }
        ).build(scope: scope, previous: nil)

        XCTAssertEqual(incremental.nodes, fresh.nodes)
        XCTAssertEqual(incremental.edges, fresh.edges)
        XCTAssertTrue(incremental.nodes.allSatisfy {
            $0.createdAt == scanTime && $0.modifiedAt == scanTime
        })
        XCTAssertEqual(fileSignature(defaultLayout), before)
    }

    func testDeletedAndMovedFilesMatchFreshBuild() async throws {
        let deleted = directory.appendingPathComponent("deleted.md")
        let original = directory.appendingPathComponent("original.md")
        let moved = directory.appendingPathComponent("moved.md")
        try "delete me".write(to: deleted, atomically: true, encoding: .utf8)
        try "move me".write(to: original, atomically: true, encoding: .utf8)
        let scanTime = Date(timeIntervalSince1970: 1_000)
        let scope = customScope(directory)
        let builder = AtlasSnapshotBuilder(
            scanner: MemoryScanner(homeDirectory: directory),
            clock: { scanTime }
        )
        let first = try await builder.build(scope: scope, previous: nil)

        try FileManager.default.removeItem(at: deleted)
        try FileManager.default.moveItem(at: original, to: moved)
        let incremental = try await builder.build(scope: scope, previous: first)
        let fresh = try await AtlasSnapshotBuilder(
            scanner: MemoryScanner(homeDirectory: directory),
            clock: { scanTime }
        ).build(scope: scope, previous: nil)

        XCTAssertEqual(incremental.nodes, fresh.nodes)
        XCTAssertEqual(incremental.edges, fresh.edges)
        XCTAssertEqual(incremental.fingerprints, fresh.fingerprints)
        XCTAssertFalse(incremental.nodes.contains {
            [deleted.lastPathComponent, original.lastPathComponent].contains(
                ($0.filePath as NSString).lastPathComponent
            )
        })
        XCTAssertTrue(incremental.nodes.contains {
            ($0.filePath as NSString).lastPathComponent == moved.lastPathComponent
        })
    }

    @MainActor
    func testStoreFailureRetainsTrustedSnapshotAndMarksItStaleWithoutTouchingDefaultLayout() async {
        let defaultLayout = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/nusto/atlas-layout.json")
        let before = fileSignature(defaultLayout)
        let layoutDirectory = directory.appendingPathComponent("layout", isDirectory: true)
        let store = MemoryStore(
            scanOperation: { _ in throw TestError.failed },
            layoutStore: LayoutPersistence(directory: layoutDirectory),
            startsBackgroundServices: false
        )
        store.seedFromDemo()
        let trustedNodes = store.nodes

        await store.refresh()

        XCTAssertEqual(store.nodes, trustedNodes)
        XCTAssertTrue(store.viewSnapshot.isStale)
        XCTAssertNotNil(store.viewSnapshot.errorMessage)
        XCTAssertEqual(fileSignature(defaultLayout), before)
    }

    @MainActor
    func testStoreRefreshPublishesOneReconciledViewSnapshot() async {
        let defaultLayout = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/nusto/atlas-layout.json")
        let before = fileSignature(defaultLayout)
        let layoutDirectory = directory.appendingPathComponent("publication-layout", isDirectory: true)
        let store = MemoryStore(
            scanOperation: { _ in [] },
            layoutStore: LayoutPersistence(directory: layoutDirectory),
            startsBackgroundServices: false
        )
        var publications: [AtlasViewSnapshot] = []
        let observation = store.$viewSnapshot.dropFirst().sink { publications.append($0) }

        await store.refresh()

        XCTAssertEqual(publications.count, 1)
        XCTAssertEqual(publications.first, .empty)
        XCTAssertEqual(fileSignature(defaultLayout), before)
        withExtendedLifetime(observation) {}
    }

    private func customScope(_ directory: URL) -> AtlasScanInput {
        AtlasScanInput(
            enabledSources: Dictionary(uniqueKeysWithValues: MemorySource.allCases.map { ($0, false) }),
            customPaths: [directory.path],
            obsidianVaultPath: nil,
            customPathExtensions: ["md"],
            workspaceCwds: []
        ).enabling(.customPath)
    }

    private func fileSignature(_ url: URL) -> FileSignature {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber,
              let modifiedAt = attributes[.modificationDate] as? Date else {
            return FileSignature(size: nil, modifiedAt: nil)
        }
        return FileSignature(size: size.uint64Value, modifiedAt: modifiedAt)
    }
}

private enum TestError: Error { case failed }

private struct FileSignature: Equatable {
    let size: UInt64?
    let modifiedAt: Date?
}

private extension AtlasScanInput {
    func enabling(_ source: MemorySource) -> Self {
        var copy = self
        copy.enabledSources[source] = true
        return copy
    }
}

private extension SHA256.Digest {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}

private final class CountingMemoryFileParser: MemoryFileParsing, @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var count: Int { lock.withLock { storage } }

    func parse(_ file: ScannedMemoryFile) throws -> ParsedMemoryFile {
        lock.withLock { storage += 1 }
        return try DefaultMemoryFileParser().parse(file)
    }
}

private actor CountingEmbeddingPipeline: EmbeddingPipelineProtocol {
    private(set) var count = 0

    func embed(_ text: String) async throws -> [Float] {
        count += 1
        return EmbeddingPipeline.hashingVectorize(text)
    }
}

private final class SequencedFileDataLoader: @unchecked Sendable {
    private let lock = NSLock()
    private let versions: [Data]
    private var reads = 0

    init(versions: [Data]) {
        self.versions = versions
    }

    var readCount: Int { lock.withLock { reads } }

    func load(_ url: URL) throws -> Data {
        lock.withLock {
            defer { reads += 1 }
            return versions[min(reads, versions.count - 1)]
        }
    }
}

private actor SuppliedNodeScanner: MemoryScanning {
    private let first: [MemoryNode]
    private let second: [MemoryNode]
    private var scanCount = 0

    init(first: [MemoryNode], second: [MemoryNode]) {
        self.first = first
        self.second = second
    }

    func scan(scope: AtlasScanInput) async throws -> [MemoryNode] {
        defer { scanCount += 1 }
        return scanCount == 0 ? first : second
    }
}
