// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Combine
import Foundation

/// Watches `~/.claude/projects/` and publishes parsed transcript deltas to
/// matching panes. File reads, JSON decoding, and token estimation live in
/// `TranscriptTailReader`; pane lookup and observable mutations stay here on
/// the main actor.
@MainActor
final class ClaudeTranscriptScanner: ObservableObject {
    private struct FileState {
        var offset: UInt64 = 0
        var remainder = Data()
    }

    private let projectsURL: URL
    private let registry: PaneAIRegistry
    private let storeProvider: (UUID) -> ContextInventoryStore
    private let subagentStoreProvider: (UUID) -> SubagentRunStore
    private let reader = TranscriptTailReader()

    nonisolated(unsafe) private var fsStream: FSEventStreamRef?
    private var fileStates: [URL: FileState] = [:]
    private var activeScans: Set<URL> = []
    private var pendingScans: Set<URL> = []

    init(
        projectsURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects", isDirectory: true),
        registry: PaneAIRegistry = .shared,
        storeProvider: @escaping (UUID) -> ContextInventoryStore,
        subagentStoreProvider: @escaping (UUID) -> SubagentRunStore
    ) {
        self.projectsURL = projectsURL
        self.registry = registry
        self.storeProvider = storeProvider
        self.subagentStoreProvider = subagentStoreProvider
    }

    func start() {
        guard fsStream == nil else { return }
        guard FileManager.default.fileExists(atPath: projectsURL.path) else { return }

        let paths = [projectsURL.path] as CFArray
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let scanner = Unmanaged<ClaudeTranscriptScanner>.fromOpaque(info)
                .takeUnretainedValue()
            let pathArray = unsafeBitCast(paths, to: CFArray.self) as! [String]
            let urls = (0..<Int(count)).map { URL(fileURLWithPath: pathArray[$0]) }
            Task { @MainActor in scanner.handleEvents(urls: urls) }
        }
        let flags = UInt32(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagUseCFTypes
        )
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            paths,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.3,
            flags
        ) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        fsStream = stream

        bootstrapExistingFiles()
    }

    deinit {
        if let stream = fsStream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    private func bootstrapExistingFiles() {
        let root = projectsURL
        let reader = self.reader
        Task { [weak self] in
            let urls = await reader.recentJSONLFiles(
                under: root,
                filenamePrefix: nil,
                limit: 8
            )
            guard let self else { return }
            for url in urls { self.requestScan(url) }
        }
    }

    private func handleEvents(urls: [URL]) {
        for url in urls where url.pathExtension == "jsonl" {
            requestScan(url)
        }
    }

    /// Coalesces file events while one actor read is in flight. This prevents
    /// two events from capturing the same offset and replaying the same line.
    private func requestScan(_ url: URL) {
        guard !activeScans.contains(url) else {
            pendingScans.insert(url)
            return
        }
        activeScans.insert(url)
        let state = fileStates[url] ?? FileState()
        Task { [weak self] in
            guard let self else { return }
            do {
                let delta = try await self.reader.readClaude(
                    url: url,
                    offset: state.offset,
                    remainder: state.remainder
                )
                self.apply(delta, for: url)
            } catch {
                self.fileStates[url] = nil
                await self.reader.forget(url: url)
            }
            self.finishScan(url)
        }
    }

    private func finishScan(_ url: URL) {
        activeScans.remove(url)
        if pendingScans.remove(url) != nil {
            requestScan(url)
        }
    }

    private func apply(_ delta: TranscriptDelta, for url: URL) {
        fileStates[url] = FileState(offset: delta.nextOffset, remainder: delta.remainder)
        for record in delta.records where !record.isSidechain {
            apply(record)
        }
    }

    private func apply(_ record: ClaudeTranscriptRecord) {
        let matchedPanes = panesMatching(cwd: record.cwd)
        for event in record.events {
            switch event {
            case .usage:
                if let model = record.model {
                    registry.claudeDefaultModel = model
                }
                for paneID in matchedPanes {
                    let store = storeProvider(paneID)
                    store.applyClaudeModelContextWindow(modelId: record.model)
                    store.ingest(event)
                    if let model = record.model {
                        registry.setModel(model, for: paneID)
                    }
                }
            case .subagentDispatch(let dispatch):
                for paneID in matchedPanes {
                    let parentLabel = registry.aiModelByPaneId[paneID]
                        .map(PaneFooterBar.prettyModel)
                    subagentStoreProvider(paneID).ingestDispatch(
                        dispatch,
                        parentModelLabel: parentLabel
                    )
                }
            case .subagentResult(let result):
                for paneID in matchedPanes {
                    subagentStoreProvider(paneID).ingestResult(result)
                }
            default:
                for paneID in matchedPanes {
                    storeProvider(paneID).ingest(event)
                }
            }
        }
    }

    private func panesMatching(cwd: String) -> [UUID] {
        registry.aiCwdByPaneId.compactMap { paneID, paneCwd in
            paneCwd == cwd ? paneID : nil
        }
    }
}
