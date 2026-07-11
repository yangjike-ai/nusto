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
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import Foundation
import Combine

@MainActor
final class MemoryStore: ObservableObject {
    @Published private(set) var nodes: [MemoryNode] = []
    @Published private(set) var edges: [MemoryEdge] = []
    /// Pre-built adjacency (neighbour IDs) keyed by node id. Lets
    /// AtlasGraphView and AtlasDetailPanel skip O(E) edge scans on every
    /// node click — the old `neighbours(of:)` was hit 3× per selection
    /// change (body, refreshVisibleLabels, nodeUnderLabel).
    @Published private(set) var adjacency: [UUID: Set<UUID>] = [:]
    /// Edges grouped by incident node — for the detail panel's
    /// connections list, which needs each edge's kind/weight (so a
    /// neighbour-id Set isn't enough).
    @Published private(set) var edgesByNode: [UUID: [MemoryEdge]] = [:]
    @Published private(set) var isScanning: Bool = false
    @Published var showSimilarityEdges: Bool = true

    /// Live, continuously-updating layout. Subscribe to `engine.positions`
    /// (an @Published [UUID: CGPoint]) for animated rendering. The engine
    /// only ticks while `start()` has been called — gate that on the atlas
    /// overlay's visibility so we burn no CPU when the user can't see it.
    let engine = LiveLayoutEngine()

    /// Convenience for callers that still want a one-shot snapshot of
    /// node positions (e.g. tests, position persistence).
    var positions: [UUID: CGPoint] { engine.positions }

    private let scanOperation: (AtlasScanInput) async throws -> [MemoryNode]
    private let layoutStore: LayoutPersistence
    private let refreshCoordinator = AtlasRefreshCoordinator()
    private var refreshActivity = AtlasRefreshActivity()
    private let homeDirectory: URL
    private let startsBackgroundServices: Bool
    private var resolvedWatchScope: AtlasWatchFilter.ResolvedScope
    private var scopeGeneration: UInt64 = 0
    // FSEventStreamRef is an OpaquePointer (non-Sendable). The C handle is
    // safe to invalidate from any thread, so reading it from the nonisolated
    // deinit is fine — silence Swift 6 strict-concurrency with the
    // `nonisolated(unsafe)` opt-out rather than wrapping every access.
    nonisolated(unsafe) private var fsStream: FSEventStreamRef?

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        scanOperation: ((AtlasScanInput) async throws -> [MemoryNode])? = nil,
        layoutStore: LayoutPersistence = LayoutPersistence(),
        startsBackgroundServices: Bool = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
    ) {
        let scanner = MemoryScanner(homeDirectory: homeDirectory)
        self.scanOperation = scanOperation ?? { scope in
            try await scanner.scan(scope: scope)
        }
        self.layoutStore = layoutStore
        self.homeDirectory = homeDirectory
        self.startsBackgroundServices = startsBackgroundServices
        self.resolvedWatchScope = AtlasWatchFilter.resolve(scope: .defaultsLegacy, home: homeDirectory)
        // Skip scanning/watching during XCTest runs by default to avoid
        // hitting real user files and causing slow or flaky test hangs.
        guard startsBackgroundServices else { return }
        // Flip the flag synchronously so consumers (AtlasFullMode) can show a
        // loading state from the very first body evaluation; without this,
        // there's a window between init returning and the Task being
        // serviced where isScanning is false AND nodes is empty, which
        // looks like "truly no memories" and flashes the empty CTA.
        self.isScanning = true
        Task { await refresh() }
        startWatching()
    }

    deinit {
        if let s = fsStream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
    }

    /// Externally-supplied scope. AppModel updates this when settings or
    /// the workspace list changes; refresh() reads it. Defaults to legacy
    /// scope for backward compat.
    var scope: AtlasScanInput = .defaultsLegacy {
        didSet {
            guard scope != oldValue else { return }
            resolvedWatchScope = AtlasWatchFilter.resolve(scope: scope, home: homeDirectory)
            scopeGeneration &+= 1
            guard startsBackgroundServices else { return }
            restartWatching()
            Task { await refresh() }
        }
    }

    func refresh() async {
        let requestedGeneration = scopeGeneration
        let requestedScope = scope
        let requestID = refreshActivity.beginRequest()
        isScanning = true
        let result = await refreshCoordinator.request(generation: requestedGeneration) {
            [weak self, requestedScope] generation in
            await self?.performRefresh(
                scope: requestedScope,
                generation: generation,
                requestID: requestID
            )
        }
        switch result {
        case .drained:
            if refreshActivity.shouldClearScanning(didDrain: true) {
                isScanning = false
            }
        case .coalesced:
            break
        case .rejected:
            // Rejected requests have no operation to mark them processed.
            // Re-check actor idleness after recording the request so either
            // this caller or the active drain leader can clear the flag.
            refreshActivity.markProcessed(requestID)
            let isIdle = await refreshCoordinator.isIdle()
            if refreshActivity.shouldClearScanning(didDrain: isIdle) {
                isScanning = false
            }
        }
    }

    private func performRefresh(
        scope: AtlasScanInput,
        generation: UInt64,
        requestID: UInt64
    ) async {
        defer { refreshActivity.markProcessed(requestID) }
        do {
            let scannedNodes = try await scanOperation(scope)
            guard generation == scopeGeneration else { return }
            var embeddings: [UUID: [Float]] = [:]
            for node in scannedNodes {
                embeddings[node.id] = try await EmbeddingPipeline.shared.embed(node.content)
                guard generation == scopeGeneration else { return }
            }
            let refsByNode = await collectReferences(nodes: scannedNodes)
            guard generation == scopeGeneration else { return }
            let explicit = EdgeBuilder.explicitEdges(nodes: scannedNodes, referencesByNode: refsByNode)
            // Adaptive similarity: at scale, the hashing-vectorizer
            // produces too many marginal matches and the graph turns into
            // visual noise. Pick a stricter threshold + a tighter
            // per-node cap so a 300-node vault renders ~600 edges instead
            // of the 1k+ that 0.78/8 generated.
            let isLarge = scannedNodes.count > 200
            let similarity = EdgeBuilder.similarityEdges(
                nodes: scannedNodes,
                embeddings: embeddings,
                threshold: isLarge ? 0.85 : 0.78,
                perNodeCap: isLarge ? 4 : 8
            )
            // First-ever load: seed the engine with one-shot positions
            // (computed + persisted). Subsequent rescans hand the engine
            // the new node/edge set; it preserves existing positions and
            // seeds new nodes near their neighbours.
            let edgesAll = explicit + similarity
            if engine.positions.isEmpty {
                let savedPositions = (try? layoutStore.load()) ?? [:]
                // 200 iterations × N² repulsion is multi-second on large
                // graphs; running it on @MainActor froze the UI when the
                // user enabled an obsidian vault with 300+ files. Hop to a
                // detached task so SwiftUI keeps responding while it runs.
                let nodesCopy = scannedNodes
                let edgesCopy = edgesAll
                let layoutIterations = isLarge ? 120 : 200
                let computedPositions = await Task.detached(priority: .userInitiated) {
                    LiveLayoutEngine.warmup(
                        nodes: nodesCopy,
                        edges: edgesCopy,
                        iterations: layoutIterations
                    )
                }.value
                guard generation == scopeGeneration else { return }
                var merged: [UUID: CGPoint] = computedPositions
                for (k, v) in savedPositions where computedPositions[k] != nil {
                    merged[k] = v
                }
                engine.seed(positions: merged)
            }
            engine.setData(nodes: scannedNodes, edges: edgesAll)
            try? layoutStore.save(engine.positions)

            guard generation == scopeGeneration else { return }
            self.nodes = scannedNodes
            self.edges = edgesAll
            self.adjacency = Self.buildAdjacency(edges: edgesAll)
            self.edgesByNode = Self.buildEdgesByNode(edges: edgesAll)
        } catch {
            print("[atlas] scan error: \(error)")
        }
    }

    private static func buildAdjacency(edges: [MemoryEdge]) -> [UUID: Set<UUID>] {
        var out: [UUID: Set<UUID>] = [:]
        for e in edges {
            out[e.from, default: []].insert(e.to)
            out[e.to,   default: []].insert(e.from)
        }
        return out
    }

    private static func buildEdgesByNode(edges: [MemoryEdge]) -> [UUID: [MemoryEdge]] {
        var out: [UUID: [MemoryEdge]] = [:]
        for e in edges {
            out[e.from, default: []].append(e)
            out[e.to,   default: []].append(e)
        }
        return out
    }

    /// Replace the live atlas with a baked-in demo set so first-run users
    /// can play with the graph before any real `~/.claude` content exists.
    /// Layout + edges are recomputed in-process; nothing touches disk.
    func seedFromDemo() {
        let demo = DemoAtlas.nodes()
        let demoEdges = EdgeBuilder.similarityEdges(
            nodes: demo,
            embeddings: Dictionary(uniqueKeysWithValues: demo.map { ($0.id, EmbeddingPipeline.hashingVectorize($0.content)) })
        )
        self.nodes = demo
        self.edges = demoEdges
        self.adjacency = Self.buildAdjacency(edges: demoEdges)
        self.edgesByNode = Self.buildEdgesByNode(edges: demoEdges)
        engine.seed(positions: LiveLayoutEngine.warmup(nodes: demo, edges: demoEdges))
        engine.setData(nodes: demo, edges: demoEdges)
    }

    /// Per-node references (was a flat global pool). Keyed by node id so
    /// `EdgeBuilder.explicitEdges` only emits an edge when *this* node's
    /// content actually mentioned the target — fixing the cartesian-product
    /// bug that made obsidian vaults look like a complete graph.
    private func collectReferences(nodes: [MemoryNode]) async -> [UUID: [String]] {
        var refsByNode: [UUID: [String]] = [:]
        for node in nodes {
            let result = try? MemoryParser.parse(
                node.content, filePath: node.filePath,
                source: node.source, projectCwd: node.projectCwd
            )
            refsByNode[node.id] = result?.references ?? []
        }
        return refsByNode
    }

    private func restartWatching() {
        stopWatching()
        startWatching()
    }

    private func stopWatching() {
        guard let stream = fsStream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        fsStream = nil
    }

    private func startWatching() {
        let watchedDirectories = resolvedWatchScope.watchDirectories
        guard !watchedDirectories.isEmpty else { return }
        let paths = watchedDirectories as CFArray

        var ctx = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, count, rawPaths, rawFlags, _ in
            guard let info else { return }
            let unretained = Unmanaged<MemoryStore>.fromOpaque(info).takeUnretainedValue()
            guard let pathArray = unsafeBitCast(rawPaths, to: CFArray.self) as? [String] else { return }
            let eventCount = min(Int(count), pathArray.count)
            let events = (0..<eventCount).map {
                AtlasWatchFilter.Event(path: pathArray[$0], flags: rawFlags[$0])
            }
            Task { @MainActor in unretained.handleFileEvents(events) }
        }

        let flags: UInt32 = UInt32(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagUseCFTypes
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &ctx,
            paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            1.0, flags
        ) else { return }

        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }
        self.fsStream = stream
    }

    private func handleFileEvents(_ events: [AtlasWatchFilter.Event]) {
        guard resolvedWatchScope.shouldRefresh(events: events) else { return }
        Task { await refresh() }
    }
}
