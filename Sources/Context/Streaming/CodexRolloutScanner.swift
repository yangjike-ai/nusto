// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Combine
import Foundation

/// Watches Codex rollout JSONL files. Tail I/O and parsing run in
/// `TranscriptTailReader`; per-pane state remains main-actor isolated.
@MainActor
final class CodexRolloutScanner: ObservableObject {
    private struct FileState {
        var offset: UInt64 = 0
        var remainder = Data()
        var currentCwd: String?
        var currentModel: String?
        var currentEffort: String?
        var usesExplicitTaskLifecycle = false
    }

    private let rootURL: URL
    private let registry: PaneAIRegistry
    private let storeProvider: (UUID) -> ContextInventoryStore
    private let reader = TranscriptTailReader()

    nonisolated(unsafe) private var fsStream: FSEventStreamRef?
    private var fileStates: [URL: FileState] = [:]
    private var activeScans: Set<URL> = []
    private var pendingScans: Set<URL> = []

    init(
        rootURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/sessions", isDirectory: true),
        registry: PaneAIRegistry = .shared,
        storeProvider: @escaping (UUID) -> ContextInventoryStore
    ) {
        self.rootURL = rootURL
        self.registry = registry
        self.storeProvider = storeProvider
    }

    func start() {
        guard fsStream == nil else { return }
        guard FileManager.default.fileExists(atPath: rootURL.path) else { return }

        let paths = [rootURL.path] as CFArray
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let scanner = Unmanaged<CodexRolloutScanner>.fromOpaque(info)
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
        let root = rootURL
        let reader = self.reader
        Task { [weak self] in
            let urls = await reader.recentJSONLFiles(
                under: root,
                filenamePrefix: "rollout-",
                limit: 8
            )
            guard let self else { return }
            for url in urls { self.requestScan(url, bootstrap: true) }
        }
    }

    private func handleEvents(urls: [URL]) {
        for url in urls where url.lastPathComponent.hasPrefix("rollout-")
            && url.pathExtension == "jsonl" {
            requestScan(url)
        }
    }

    private func requestScan(_ url: URL, bootstrap: Bool = false) {
        guard !activeScans.contains(url) else {
            // A normal scan already starting from offset zero is sufficient
            // if an FSEvent beats bootstrap discovery to this URL.
            if !bootstrap { pendingScans.insert(url) }
            return
        }
        activeScans.insert(url)
        let state = fileStates[url] ?? FileState()
        Task { [weak self] in
            guard let self else { return }
            do {
                let delta: CodexTranscriptDelta
                if bootstrap && state.offset == 0 {
                    delta = try await self.reader.readCodexBootstrap(url: url)
                } else {
                    delta = try await self.reader.readCodex(
                        url: url,
                        offset: state.offset,
                        remainder: state.remainder
                    )
                }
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

    private func apply(_ delta: CodexTranscriptDelta, for url: URL) {
        if delta.didReset { fileStates[url] = FileState() }
        fileStates[url, default: FileState()].offset = delta.nextOffset
        fileStates[url, default: FileState()].remainder = delta.remainder
        for event in delta.events {
            apply(event, fileURL: url)
        }
    }

    private func apply(_ event: CodexRolloutParser.Event, fileURL url: URL) {
        switch event {
        case .sessionMeta(let cwd):
            fileStates[url, default: FileState()].currentCwd = cwd
        case .turnContext(let cwd, let model, let effort):
            fileStates[url, default: FileState()].currentCwd = cwd
            if let model { fileStates[url, default: FileState()].currentModel = model }
            if let effort { fileStates[url, default: FileState()].currentEffort = effort }
            let panes = panesMatching(cwd: cwd)
            for paneID in panes {
                if let model { registry.setModel(model, for: paneID) }
                if let effort { registry.setEffort(effort, for: paneID) }
            }
            for paneID in panes {
                registry.setBusy(true, for: paneID)
            }
        case .taskStarted:
            fileStates[url, default: FileState()].usesExplicitTaskLifecycle = true
            guard let cwd = fileStates[url]?.currentCwd else { return }
            for paneID in panesMatching(cwd: cwd) {
                registry.setBusy(true, for: paneID)
            }
        case .taskComplete, .turnAborted:
            fileStates[url, default: FileState()].usesExplicitTaskLifecycle = true
            guard let cwd = fileStates[url]?.currentCwd else { return }
            for paneID in panesMatching(cwd: cwd) {
                registry.setBusy(false, for: paneID)
            }
        case .tokenCount(let usage):
            // Codex emits token_count repeatedly between tool calls while
            // the same task is still running. It updates context usage but
            // is not an idle edge; task_complete owns that transition.
            guard let cwd = fileStates[url]?.currentCwd else { return }
            let model = fileStates[url]?.currentModel
            let effort = fileStates[url]?.currentEffort
            let panes = panesMatching(cwd: cwd)
            for paneID in panes {
                storeProvider(paneID).ingestCodexUsage(
                    input: usage.inputTokens,
                    cached: usage.cachedInputTokens,
                    contextWindow: usage.modelContextWindow
                )
                if let model { registry.setModel(model, for: paneID) }
                if let effort { registry.setEffort(effort, for: paneID) }
            }
            // Compatibility for rollout schemas predating task_started /
            // task_complete. Their final token_count remains the only idle
            // edge available. Current schemas never take this branch.
            if fileStates[url]?.usesExplicitTaskLifecycle != true {
                for paneID in panes {
                    registry.setBusy(false, for: paneID)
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

#if DEBUG
extension CodexRolloutScanner {
    func _test_processLine(_ line: String, fileURL: URL) {
        guard let event = CodexRolloutParser.parse(line: line) else { return }
        apply(event, fileURL: fileURL)
    }
}
#endif
