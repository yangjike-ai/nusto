// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Combine
import Foundation

/// Watches kimi `wire.jsonl` transcripts under `~/.kimi-code/sessions/
/// wd_*/session_*/agents/main/wire.jsonl`. Tail I/O and parsing run in
/// `TranscriptTailReader`; per-pane state remains main-actor isolated.
///
/// Unlike claude/codex transcripts, wire.jsonl lines don't carry a cwd.
/// Each file maps to its session's working directory via
/// `~/.kimi-code/session_index.jsonl` (one `{"sessionId","sessionDir",
/// "workDir"}` object per line), falling back to the session's own
/// `state.json`. Panes are then matched by the same cwd-equality rule the
/// claude/codex scanners use.
@MainActor
final class KimiWireScanner: ObservableObject {
    private struct FileState {
        var offset: UInt64 = 0
        var remainder = Data()
        var currentModel: String?
        var currentModelAlias: String?
        var currentEffort: String?
    }

    private let rootURL: URL
    private let indexURL: URL
    private let registry: PaneAIRegistry
    private let storeProvider: (UUID) -> ContextInventoryStore
    private let configProvider: () -> KimiConfigReader.Defaults
    private let reader = TranscriptTailReader()

    nonisolated(unsafe) private var fsStream: FSEventStreamRef?
    private var fileStates: [URL: FileState] = [:]
    private var activeScans: Set<URL> = []
    private var pendingScans: Set<URL> = []
    /// sessionDir path → workDir, lazily filled from session_index.jsonl /
    /// state.json.
    private var workDirBySessionDir: [String: String] = [:]
    /// workDir → the newest (by mtime) main wire.jsonl seen for it. A
    /// restarted kimi session in the same directory writes a fresh
    /// wire.jsonl; events from the superseded file must not leak into the
    /// pane's store, or the popover would mix the old session's totals
    /// with the new session's context window.
    private var latestWireByWorkDir: [String: URL] = [:]
    private var cachedConfig: KimiConfigReader.Defaults?

    init(
        rootURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".kimi-code/sessions", isDirectory: true),
        indexURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".kimi-code/session_index.jsonl"),
        registry: PaneAIRegistry = .shared,
        storeProvider: @escaping (UUID) -> ContextInventoryStore,
        configProvider: @escaping () -> KimiConfigReader.Defaults = { KimiConfigReader.load() }
    ) {
        self.rootURL = rootURL
        self.indexURL = indexURL
        self.registry = registry
        self.storeProvider = storeProvider
        self.configProvider = configProvider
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
            let scanner = Unmanaged<KimiWireScanner>.fromOpaque(info)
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
                filenamePrefix: "wire",
                limit: 8
            )
            guard let self else { return }
            // Same-workDir sessions share a pane store; replay only the
            // newest wire file per workDir so an old session's totals
            // don't overwrite the current session's.
            var newestByWorkDir: [String: URL] = [:]
            var unmapped: [URL] = []
            for url in urls where Self.isMainWireFile(url) {
                guard let workDir = self.workDir(for: url) else {
                    unmapped.append(url)
                    continue
                }
                if let existing = newestByWorkDir[workDir],
                   Self.mtime(of: existing) >= Self.mtime(of: url) {
                    continue
                }
                newestByWorkDir[workDir] = url
            }
            for url in newestByWorkDir.values + unmapped {
                self.requestScan(url)
            }
        }
    }

    private func handleEvents(urls: [URL]) {
        for url in urls where Self.isMainWireFile(url) {
            requestScan(url)
        }
    }

    /// Only `agents/main/wire.jsonl` — subagent transcripts
    /// (`agents/agent-N/wire.jsonl`) are out of scope for the core
    /// integration.
    private static func isMainWireFile(_ url: URL) -> Bool {
        guard url.lastPathComponent == "wire.jsonl" else { return false }
        let agentDir = url.deletingLastPathComponent()
        return agentDir.lastPathComponent == "main"
            && agentDir.deletingLastPathComponent().lastPathComponent == "agents"
    }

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
                let delta = try await self.reader.readKimi(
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

    private func apply(_ delta: KimiTranscriptDelta, for url: URL) {
        if delta.didReset { fileStates[url] = FileState() }
        fileStates[url, default: FileState()].offset = delta.nextOffset
        fileStates[url, default: FileState()].remainder = delta.remainder
        for event in delta.events {
            apply(event, fileURL: url)
        }
    }

    private func apply(_ event: KimiWireParser.Event, fileURL url: URL) {
        // Drop events from superseded sessions of the same workDir (see
        // latestWireByWorkDir). Unresolvable workDirs pass through — the
        // per-event guards below already no-op on them.
        if let workDir = workDir(for: url), !acceptEvents(from: url, workDir: workDir) {
            return
        }
        switch event {
        case .turnPrompt, .turnSteer:
            // turn.prompt starts a turn; a user-origin turn.steer means
            // the user injected input mid-turn — either way the pane is
            // working. (Background-task steers never parse into events.)
            guard let workDir = workDir(for: url) else { return }
            for paneID in panesMatching(cwd: workDir) {
                registry.setBusy(true, for: paneID)
            }
        case .stepEnd(_, let finishReason):
            guard finishReason == "end_turn" else { return }
            guard let workDir = workDir(for: url) else { return }
            for paneID in panesMatching(cwd: workDir) {
                registry.setBusy(false, for: paneID)
            }
        case .llmRequest(let model, let modelAlias, let thinkingEffort, let maxTokens):
            // The short id ("k3") renders best in the footer; the alias
            // ("kimi-code/k3") is the config key for max_context_size.
            let display = model ?? modelAlias
            if let display { fileStates[url, default: FileState()].currentModel = display }
            if let modelAlias { fileStates[url, default: FileState()].currentModelAlias = modelAlias }
            if let thinkingEffort { fileStates[url, default: FileState()].currentEffort = thinkingEffort }
            guard let workDir = workDir(for: url) else { return }
            // The wire's own maxTokens beats the config.toml lookup.
            let window = maxTokens
                ?? contextWindow(forModel: modelAlias ?? fileStates[url]?.currentModelAlias)
            for paneID in panesMatching(cwd: workDir) {
                if let display { registry.setModel(display, for: paneID) }
                if let thinkingEffort { registry.setEffort(thinkingEffort, for: paneID) }
                // A session's first llm.request means kimi is up but the
                // opening turn hasn't completed — ingest an explicit zero
                // so the CTX bar leaves the shimmer now instead of at the
                // first usage.record. Only while the store is still cold:
                // a mid-session request must never reset real totals (the
                // bar would saw-tooth between turns).
                let store = storeProvider(paneID)
                if store.isLoading {
                    store.ingestKimiUsage(
                        input: 0, cacheRead: 0, cacheCreation: 0, output: 0,
                        contextWindow: window
                    )
                }
            }
        case .usageRecord(let model, let usage):
            guard let workDir = workDir(for: url) else { return }
            let state = fileStates[url]
            let window = contextWindow(forModel: model ?? state?.currentModelAlias)
            let panes = panesMatching(cwd: workDir)
            for paneID in panes {
                storeProvider(paneID).ingestKimiUsage(
                    input: usage.inputOther,
                    cacheRead: usage.inputCacheRead,
                    cacheCreation: usage.inputCacheCreation,
                    output: usage.output,
                    contextWindow: window
                )
                if let model = state?.currentModel { registry.setModel(model, for: paneID) }
                if let effort = state?.currentEffort { registry.setEffort(effort, for: paneID) }
            }
        case .subagentDispatch(let dispatch):
            guard let workDir = workDir(for: url) else { return }
            let parentModel = fileStates[url]?.currentModel
            for paneID in panesMatching(cwd: workDir) {
                registry.subagentStore(for: paneID)
                    .ingestDispatch(dispatch, parentModelLabel: parentModel)
            }
        case .subagentResult(let result):
            guard let workDir = workDir(for: url) else { return }
            for paneID in panesMatching(cwd: workDir) {
                registry.subagentStore(for: paneID).ingestResult(result)
            }
        }
    }

    private func panesMatching(cwd: String) -> [UUID] {
        registry.aiCwdByPaneId.compactMap { paneID, paneCwd in
            paneCwd == cwd ? paneID : nil
        }
    }

    /// Returns true when `url` is the newest known wire file for
    /// `workDir`, recording it when it replaces an older file. First file
    /// seen for a workDir wins until a newer-mtime file shows up.
    private func acceptEvents(from url: URL, workDir: String) -> Bool {
        guard let current = latestWireByWorkDir[workDir] else {
            latestWireByWorkDir[workDir] = url
            return true
        }
        if current == url { return true }
        guard Self.mtime(of: url) > Self.mtime(of: current) else { return false }
        latestWireByWorkDir[workDir] = url
        return true
    }

    private static func mtime(of url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate ?? .distantPast
    }

    /// Map a wire.jsonl URL to its session's working directory. Results
    /// are cached per session dir; a miss re-reads the (small) session
    /// index so sessions created after nusto launched resolve too.
    private func workDir(for fileURL: URL) -> String? {
        let sessionDir = fileURL
            .deletingLastPathComponent()  // → agents/main/
            .deletingLastPathComponent()  // → agents/
            .deletingLastPathComponent()  // → session_<uuid>/
        let key = sessionDir.path
        if let cached = workDirBySessionDir[key] { return cached }

        if let text = try? String(contentsOf: indexURL, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let dir = obj["sessionDir"] as? String,
                      let work = obj["workDir"] as? String
                else { continue }
                workDirBySessionDir[dir] = work
            }
        }
        if let found = workDirBySessionDir[key] { return found }

        // Fallback: each session's state.json carries its workDir.
        let stateURL = sessionDir.appendingPathComponent("state.json")
        if let data = try? Data(contentsOf: stateURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let work = obj["workDir"] as? String {
            workDirBySessionDir[key] = work
            return work
        }
        return nil
    }

    /// Context window for a model alias ("kimi-code/k3") from the
    /// `max_context_size` entries in `~/.kimi-code/config.toml`. Reloads
    /// once on a miss so a config written after our first read (model
    /// added, kimi updated) still resolves.
    private func contextWindow(forModel model: String?) -> Int? {
        guard let model, !model.isEmpty else { return nil }
        if cachedConfig == nil { cachedConfig = configProvider() }
        if let window = cachedConfig?.maxContextByModel[model] { return window }
        cachedConfig = configProvider()
        return cachedConfig?.maxContextByModel[model]
    }
}

#if DEBUG
extension KimiWireScanner {
    func _test_processLine(_ line: String, fileURL: URL) {
        guard let event = KimiWireParser.parse(line: line) else { return }
        apply(event, fileURL: fileURL)
    }
}
#endif
