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
        let incrementalBuilder = AtlasSnapshotBuilder(
            scanner: MemoryScanner(homeDirectory: directory)
        )
        let first = try await incrementalBuilder.build(scope: scope, previous: nil)

        try "[Gamma](gamma.md)\nsecond version".write(to: beta, atomically: true, encoding: .utf8)
        let incremental = try await incrementalBuilder.build(scope: scope, previous: first)
        let fresh = try await AtlasSnapshotBuilder(
            scanner: MemoryScanner(homeDirectory: directory)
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
