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
import Foundation

protocol MemoryScanning: Sendable {
    func scan(scope: AtlasScanInput) async throws -> [MemoryNode]
}

/// Production scanners expose source records so the builder can fingerprint
/// bytes before parsing. The smaller `MemoryScanning` seam remains available
/// for existing injected scan closures and compatibility callers.
protocol IncrementalMemoryScanning: MemoryScanning {
    func scanFiles(scope: AtlasScanInput) async throws -> [ScannedMemoryFile]
}

struct ClosureMemoryScanner: MemoryScanning {
    let operation: @Sendable (AtlasScanInput) async throws -> [MemoryNode]

    func scan(scope: AtlasScanInput) async throws -> [MemoryNode] {
        try await operation(scope)
    }
}

struct ScannedMemoryFile: Sendable {
    let filePath: String
    let sourceBytes: Data
    let text: String
    let source: MemorySource
    let projectCwd: String?
    let modifiedAt: Date
}

struct ParsedMemoryFile: Sendable {
    let nodes: [MemoryNode]
    let referencesByNode: [UUID: [String]]
}

protocol MemoryFileParsing: Sendable {
    func parse(_ file: ScannedMemoryFile) throws -> ParsedMemoryFile
}

struct DefaultMemoryFileParser: MemoryFileParsing {
    func parse(_ file: ScannedMemoryFile) throws -> ParsedMemoryFile {
        let result = try MemoryParser.parse(
            file.text,
            filePath: file.filePath,
            source: file.source,
            projectCwd: file.projectCwd
        )
        var nodes = result.nodes
        for index in nodes.indices {
            nodes[index].createdAt = file.modifiedAt
            nodes[index].modifiedAt = file.modifiedAt
        }
        let references = Dictionary(uniqueKeysWithValues: nodes.map { node in
            (node.id, MemoryParser.references(in: node.content, source: node.source))
        })
        return ParsedMemoryFile(nodes: nodes, referencesByNode: references)
    }
}

struct AtlasSnapshot: Sendable {
    let nodes: [MemoryNode]
    let edges: [MemoryEdge]
    let fingerprints: [String: String]
    let referencesByNode: [UUID: [String]]

    /// Internal build cache. It is intentionally not part of the view model;
    /// retaining it here makes reuse explicit and tied to the supplied
    /// previous snapshot rather than hidden actor state.
    let embeddingsByNode: [UUID: [Float]]
}

actor AtlasSnapshotBuilder {
    private let scanner: any MemoryScanning
    private let embeddingPipeline: any EmbeddingPipelineProtocol
    private let parser: any MemoryFileParsing

    init(
        scanner: any MemoryScanning,
        embeddingPipeline: any EmbeddingPipelineProtocol = EmbeddingPipeline.shared,
        parser: any MemoryFileParsing = DefaultMemoryFileParser()
    ) {
        self.scanner = scanner
        self.embeddingPipeline = embeddingPipeline
        self.parser = parser
    }

    func build(scope: AtlasScanInput, previous: AtlasSnapshot?) async throws -> AtlasSnapshot {
        if let incrementalScanner = scanner as? any IncrementalMemoryScanning {
            let files = try await incrementalScanner.scanFiles(scope: scope)
            return try await build(files: files, previous: previous)
        }
        let nodes = try await scanner.scan(scope: scope)
        return try await build(scannedNodes: nodes, previous: previous)
    }

    private func build(
        files: [ScannedMemoryFile],
        previous: AtlasSnapshot?
    ) async throws -> AtlasSnapshot {
        let previousNodesByPath = Dictionary(grouping: previous?.nodes ?? [], by: \MemoryNode.filePath)
        var fingerprints: [String: String] = [:]
        var nodes: [MemoryNode] = []
        var referencesByNode: [UUID: [String]] = [:]
        var embeddingsByNode: [UUID: [Float]] = [:]
        var seen = Set<UUID>()

        for file in files {
            let fingerprint = Self.sha256(file.sourceBytes)
            fingerprints[file.filePath] = fingerprint

            let previousNodes = previousNodesByPath[file.filePath] ?? []
            let canReuseFile = previous?.fingerprints[file.filePath] == fingerprint
                && !previousNodes.isEmpty
                && previousNodes.allSatisfy {
                    $0.filePath == file.filePath
                        && $0.source == file.source
                        && $0.projectCwd == file.projectCwd
                        && $0.id == MemoryNode.stableId(
                            filePath: $0.filePath,
                            sectionPath: $0.sectionPath
                        )
                        && previous?.referencesByNode[$0.id] != nil
                        && previous?.embeddingsByNode[$0.id] != nil
                }

            if canReuseFile, let previous {
                for node in previousNodes where seen.insert(node.id).inserted {
                    nodes.append(node)
                    referencesByNode[node.id] = previous.referencesByNode[node.id]
                    embeddingsByNode[node.id] = previous.embeddingsByNode[node.id]
                }
                continue
            }

            let parsed = try parser.parse(file)
            for node in parsed.nodes where seen.insert(node.id).inserted {
                nodes.append(node)
                referencesByNode[node.id] = parsed.referencesByNode[node.id] ?? []
                embeddingsByNode[node.id] = try await embeddingPipeline.embed(node.content)
            }
        }

        return Self.makeSnapshot(
            nodes: nodes,
            fingerprints: fingerprints,
            referencesByNode: referencesByNode,
            embeddingsByNode: embeddingsByNode
        )
    }

    /// Compatibility path for existing injected scanners. Production uses
    /// `scanFiles`, which is the path that avoids parsing unchanged files.
    private func build(
        scannedNodes: [MemoryNode],
        previous: AtlasSnapshot?
    ) async throws -> AtlasSnapshot {
        let uniquePaths = Set(scannedNodes.map(\MemoryNode.filePath))
        var fingerprints: [String: String] = [:]
        for path in uniquePaths {
            fingerprints[path] = try Self.sha256(Data(contentsOf: URL(fileURLWithPath: path)))
        }

        var referencesByNode: [UUID: [String]] = [:]
        var embeddingsByNode: [UUID: [Float]] = [:]
        for node in scannedNodes {
            let canReuse = previous?.fingerprints[node.filePath] == fingerprints[node.filePath]
                && previous?.nodes.contains(where: { $0.id == node.id }) == true
            if canReuse,
               let references = previous?.referencesByNode[node.id],
               let embedding = previous?.embeddingsByNode[node.id] {
                referencesByNode[node.id] = references
                embeddingsByNode[node.id] = embedding
            } else {
                referencesByNode[node.id] = MemoryParser.references(
                    in: node.content,
                    source: node.source
                )
                embeddingsByNode[node.id] = try await embeddingPipeline.embed(node.content)
            }
        }
        return Self.makeSnapshot(
            nodes: scannedNodes,
            fingerprints: fingerprints,
            referencesByNode: referencesByNode,
            embeddingsByNode: embeddingsByNode
        )
    }

    private static func makeSnapshot(
        nodes: [MemoryNode],
        fingerprints: [String: String],
        referencesByNode: [UUID: [String]],
        embeddingsByNode: [UUID: [Float]]
    ) -> AtlasSnapshot {
        let explicit = EdgeBuilder.explicitEdges(
            nodes: nodes,
            referencesByNode: referencesByNode
        )
        let isLarge = nodes.count > 200
        let similarity = EdgeBuilder.similarityEdges(
            nodes: nodes,
            embeddings: embeddingsByNode,
            threshold: isLarge ? 0.85 : 0.78,
            perNodeCap: isLarge ? 4 : 8
        )
        return AtlasSnapshot(
            nodes: nodes,
            edges: explicit + similarity,
            fingerprints: fingerprints,
            referencesByNode: referencesByNode,
            embeddingsByNode: embeddingsByNode
        )
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
