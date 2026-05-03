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
    private let pinnedStore: PinnedMemoryStore
    // FSEventStreamRef is an OpaquePointer (non-Sendable). The C handle is
    // safe to invalidate from any thread, so reading it from the nonisolated
    // deinit is fine — silence Swift 6 strict-concurrency with the
    // `nonisolated(unsafe)` opt-out rather than wrapping every access.
    nonisolated(unsafe) private var fsStream: FSEventStreamRef?

    init() {
        self.scanner = MemoryScanner()
        self.layoutStore = LayoutPersistence()
        self.pinnedStore = PinnedMemoryStore()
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

    func refresh() async {
        isScanning = true
        defer { isScanning = false }

        do {
            let scannedNodes = try await scanner.scan()
            var embeddings: [UUID: [Float]] = [:]
            for node in scannedNodes {
                embeddings[node.id] = try await EmbeddingPipeline.shared.embed(node.content)
            }
            let allReferences = await collectReferences(nodes: scannedNodes)
            let explicit = EdgeBuilder.explicitEdges(nodes: scannedNodes, references: allReferences)
            let similarity = EdgeBuilder.similarityEdges(nodes: scannedNodes, embeddings: embeddings)
            // First-ever load: seed the engine with one-shot positions
            // (computed + persisted). Subsequent rescans hand the engine
            // the new node/edge set; it preserves existing positions and
            // seeds new nodes near their neighbours.
            let edgesAll = explicit + similarity
            if engine.positions.isEmpty {
                let savedPositions = (try? layoutStore.load()) ?? [:]
                let computedPositions = ForceDirectedLayout.compute(nodes: scannedNodes, edges: edgesAll)
                var merged: [UUID: CGPoint] = computedPositions
                for (k, v) in savedPositions where computedPositions[k] != nil {
                    merged[k] = v
                }
                engine.seed(positions: merged)
            }
            engine.setData(nodes: scannedNodes, edges: edgesAll)
            try? layoutStore.save(engine.positions)

            self.nodes = applyingPinned(to: scannedNodes)
            self.edges = edgesAll
        } catch {
            print("[atlas] scan error: \(error)")
        }
    }

    /// Toggle pinned state for a node. Persists across runs and updates
    /// the published `nodes` so the UI re-renders immediately.
    func togglePin(_ node: MemoryNode) {
        let updated = pinnedStore.toggle(node)
        nodes = nodes.map { n in
            var copy = n
            copy.pinned = updated.contains(PinnedMemoryStore.nodeKey(n))
            return copy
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
        self.nodes = applyingPinned(to: demo)
        self.edges = demoEdges
        engine.seed(positions: ForceDirectedLayout.compute(nodes: demo, edges: demoEdges))
        engine.setData(nodes: nodes, edges: demoEdges)
    }

    private func applyingPinned(to nodes: [MemoryNode]) -> [MemoryNode] {
        let pinned = pinnedStore.load()
        return nodes.map { n in
            var copy = n
            copy.pinned = pinned.contains(PinnedMemoryStore.nodeKey(n))
            return copy
        }
    }

    private func collectReferences(nodes: [MemoryNode]) async -> [String] {
        var allRefs: [String] = []
        for node in nodes {
            let result = try? MemoryParser.parse(node.content, filePath: node.filePath, source: node.source, projectCwd: node.projectCwd)
            allRefs.append(contentsOf: result?.references ?? [])
        }
        return allRefs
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
