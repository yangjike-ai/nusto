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

    private let scanner: MemoryScanner
    private let layoutStore: LayoutPersistence
    // FSEventStreamRef is an OpaquePointer (non-Sendable). The C handle is
    // safe to invalidate from any thread, so reading it from the nonisolated
    // deinit is fine — silence Swift 6 strict-concurrency with the
    // `nonisolated(unsafe)` opt-out rather than wrapping every access.
    nonisolated(unsafe) private var fsStream: FSEventStreamRef?

    init() {
        self.scanner = MemoryScanner()
        self.layoutStore = LayoutPersistence()
        // Skip scanning during XCTest runs to avoid hitting real ~/.claude files
        // and causing slow/flaky test hangs. Deviation from plan: test-environment safety.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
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
    var scope: AtlasScanInput = .defaultsLegacy

    func refresh() async {
        isScanning = true
        defer { isScanning = false }

        do {
            let scannedNodes = try await scanner.scan(scope: scope)
            var embeddings: [UUID: [Float]] = [:]
            for node in scannedNodes {
                embeddings[node.id] = try await EmbeddingPipeline.shared.embed(node.content)
            }
            let refsByNode = await collectReferences(nodes: scannedNodes)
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
                // For large graphs, expand the layout bounds (more area
                // per node) and cut iterations: 314 nodes hitting the
                // 1200×800 default repel each other into the bounds clamp
                // and end up plastered onto the rectangle's edges (the
                // user-screenshotted "wall of dots"). With more area and
                // fewer iterations the seed is good enough — the live
                // engine no longer animates large graphs anyway, so the
                // initial pass doesn't need to converge perfectly.
                let layoutBounds = isLarge
                    ? CGRect(x: 0, y: 0, width: 2400, height: 1600)
                    : CGRect(x: 0, y: 0, width: 1200, height: 800)
                let layoutIterations = isLarge ? 80 : 200
                let computedPositions = await Task.detached(priority: .userInitiated) {
                    ForceDirectedLayout.compute(
                        nodes: nodesCopy, edges: edgesCopy,
                        bounds: layoutBounds, iterations: layoutIterations
                    )
                }.value
                var merged: [UUID: CGPoint] = computedPositions
                for (k, v) in savedPositions where computedPositions[k] != nil {
                    merged[k] = v
                }
                engine.seed(positions: merged)
            }
            engine.setData(nodes: scannedNodes, edges: edgesAll)
            try? layoutStore.save(engine.positions)

            self.nodes = scannedNodes
            self.edges = edgesAll
        } catch {
            print("[atlas] scan error: \(error)")
        }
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
        engine.seed(positions: ForceDirectedLayout.compute(nodes: demo, edges: demoEdges))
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

    private func startWatching() {
        let homeDir = FileManager.default.homeDirectoryForCurrentUser
        let paths = [
            homeDir.appendingPathComponent(".claude").path
        ] as CFArray

        var ctx = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let unretained = Unmanaged<MemoryStore>.fromOpaque(info).takeUnretainedValue()
            Task { @MainActor in await unretained.refresh() }
        }

        let flags: UInt32 = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &ctx,
            paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            1.0, flags
        ) else { return }

        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.fsStream = stream
    }
}
