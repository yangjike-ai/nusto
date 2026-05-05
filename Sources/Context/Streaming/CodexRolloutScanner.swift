// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import Combine

/// Watches `~/.codex/sessions/` for rollout JSONL changes and feeds
/// per-pane `ContextInventoryStore`s with codex-flavored token usage.
///
/// Mirrors `ClaudeTranscriptScanner`: FSEvents driven, per-file resume
/// offsets, bootstrap tail-scan of recent files. Differences: the
/// directory layout is `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`
/// (recursive watch), and per-file state also tracks the most recently
/// observed cwd so token_count events can be matched to a pane without
/// re-scanning the file head.
@MainActor
final class CodexRolloutScanner: ObservableObject {
    private let rootURL: URL
    private let registry: PaneAIRegistry
    private let storeProvider: (UUID) -> ContextInventoryStore

    nonisolated(unsafe) private var fsStream: FSEventStreamRef?

    private struct FileState {
        var resumeOffset: UInt64 = 0
        var currentCwd: String?
        var currentModel: String?
        var currentEffort: String?
    }
    private var fileStates: [URL: FileState] = [:]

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
        var ctx = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let scanner = Unmanaged<CodexRolloutScanner>.fromOpaque(info)
                .takeUnretainedValue()
            let pathArr = unsafeBitCast(paths, to: CFArray.self) as! [String]
            let n = Int(count)
            let urls = (0..<n).map { URL(fileURLWithPath: pathArr[$0]) }
            Task { @MainActor in scanner.handleEvents(urls: urls) }
        }
        let flags: UInt32 = UInt32(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagUseCFTypes
        )
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &ctx,
            paths,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.3, flags
        ) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        fsStream = stream

        bootstrapExistingFiles()
    }

    deinit {
        if let s = fsStream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
    }

    // MARK: - Bootstrap

    private func bootstrapExistingFiles() {
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var candidates: [(URL, Date)] = []
        for case let url as URL in enumerator {
            guard url.lastPathComponent.hasPrefix("rollout-"),
                  url.pathExtension == "jsonl",
                  let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  v.isRegularFile == true else { continue }
            candidates.append((url, v.contentModificationDate ?? .distantPast))
        }
        let recent = candidates
            .sorted(by: { $0.1 > $1.1 })
            .prefix(8)
            .map(\.0)
        for url in recent { tailScan(url: url, lines: 12) }
    }

    private func tailScan(url: URL, lines n: Int) {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            fileStates[url] = FileState(resumeOffset: 0)
            return
        }
        let allLines = text.components(separatedBy: "\n").filter { !$0.isEmpty }
        // Always read the file head for session_meta — needed for cwd before
        // we trust later-line token_count events.
        for line in allLines.prefix(8) { processLine(line, in: url) }
        for line in allLines.suffix(n) { processLine(line, in: url) }
        fileStates[url, default: FileState()].resumeOffset = UInt64(data.count)
    }

    // MARK: - FSEvent handling

    private func handleEvents(urls: [URL]) {
        for url in urls {
            guard url.lastPathComponent.hasPrefix("rollout-"),
                  url.pathExtension == "jsonl" else { continue }
            readNewBytes(at: url)
        }
    }

    private func readNewBytes(at url: URL) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            fileStates[url] = nil
            return
        }
        defer { try? handle.close() }
        let prev = fileStates[url]?.resumeOffset ?? 0
        do {
            try handle.seek(toOffset: prev)
        } catch {
            fileStates[url] = FileState(resumeOffset: 0)
            return
        }
        let fresh = handle.availableData
        guard !fresh.isEmpty else { return }
        fileStates[url, default: FileState()].resumeOffset = prev + UInt64(fresh.count)

        guard let text = String(data: fresh, encoding: .utf8) else { return }
        for line in text.components(separatedBy: "\n") where !line.isEmpty {
            processLine(line, in: url)
        }
    }

    // MARK: - Parse + dispatch

    private func processLine(_ line: String, in url: URL) {
        guard let event = CodexRolloutParser.parse(line: line) else { return }
        switch event {
        case .sessionMeta(let cwd):
            fileStates[url, default: FileState()].currentCwd = cwd
        case .turnContext(let cwd, let model, let effort):
            fileStates[url, default: FileState()].currentCwd = cwd
            if let model { fileStates[url, default: FileState()].currentModel = model }
            if let effort { fileStates[url, default: FileState()].currentEffort = effort }
            // Push model + effort to the registry as soon as we see them.
            // turn_context appears at session start (before any token_count
            // event), so the footer can show the model name immediately
            // without waiting for the user to send a message.
            for paneId in panesMatching(cwd: cwd) {
                if let model { registry.setModel(model, for: paneId) }
                if let effort { registry.setEffort(effort, for: paneId) }
            }
            for paneId in panesMatching(cwd: cwd) {
                registry.setBusy(true, for: paneId)
            }
        case .tokenCount(let usage):
            guard let cwd = fileStates[url]?.currentCwd else { return }
            let model = fileStates[url]?.currentModel
            let effort = fileStates[url]?.currentEffort
            for paneId in panesMatching(cwd: cwd) {
                storeProvider(paneId).ingestCodexUsage(
                    input: usage.inputTokens,
                    cached: usage.cachedInputTokens,
                    contextWindow: usage.modelContextWindow
                )
                if let model { registry.setModel(model, for: paneId) }
                if let effort { registry.setEffort(effort, for: paneId) }
            }
            for paneId in panesMatching(cwd: cwd) {
                registry.setBusy(false, for: paneId)
            }
        }
    }

    private func panesMatching(cwd: String) -> [UUID] {
        registry.aiCwdByPaneId.compactMap { (paneId, paneCwd) in
            paneCwd == cwd ? paneId : nil
        }
    }
}

#if DEBUG
extension CodexRolloutScanner {
    /// Test-only: drive the per-line parser path without spinning up
    /// FSEvents. Bypasses the resumeOffset bookkeeping, which is fine
    /// since tests never call `start()`.
    func _test_processLine(_ line: String, fileURL: URL) {
        processLine(line, in: fileURL)
    }
}
#endif
