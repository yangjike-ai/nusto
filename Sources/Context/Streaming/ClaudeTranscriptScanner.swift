// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import Combine

/// Watches `~/.claude/projects/` for transcript JSONL changes and feeds
/// per-pane `ContextInventoryStore`s with parsed usage events.
///
/// Claude Code persists every conversation turn to
/// `~/.claude/projects/<sanitized-cwd>/<session-id>.jsonl` — an append-only
/// log where each line is a JSON object. Assistant turns include
/// `message.usage` (input / output / cache tokens), which is what fills the
/// per-pane context bar.
///
/// We avoid `--output-format=stream-json` capture (would require splicing
/// the PTY) by reading the persistent log instead. FSEvents driven, so
/// updates land in the UI within a few hundred milliseconds of a turn.
@MainActor
final class ClaudeTranscriptScanner: ObservableObject {
    private let projectsURL: URL
    private let registry: PaneAIRegistry
    private let storeProvider: (UUID) -> ContextInventoryStore
    private let subagentStoreProvider: (UUID) -> SubagentRunStore

    nonisolated(unsafe) private var fsStream: FSEventStreamRef?
    /// Per-file resume offset so we don't re-parse content we've already seen.
    private var byteOffsets: [URL: UInt64] = [:]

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
        guard FileManager.default.fileExists(atPath: projectsURL.path) else {
            // No claude data yet — the scanner sits idle. If claude runs
            // for the first time later, we won't pick it up until restart.
            // Acceptable trade-off for v1; could re-arm via a short timer
            // if it becomes a real annoyance.
            return
        }

        let paths = [projectsURL.path] as CFArray
        var ctx = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let scanner = Unmanaged<ClaudeTranscriptScanner>.fromOpaque(info)
                .takeUnretainedValue()
            let pathArr = unsafeBitCast(paths, to: CFArray.self) as! [String]
            let n = Int(count)
            let urls = (0..<n).map { URL(fileURLWithPath: pathArr[$0]) }
            Task { @MainActor in scanner.handleEvents(urls: urls) }
        }
        // UseCFTypes makes paths a CFArrayRef (safe to bridge to [String]).
        // Without it, paths is `const char *const *` and unsafeBitCast to
        // CFArray crashes with EXC_BAD_ACCESS.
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

        // Bootstrap: bring already-existing transcripts forward so a
        // newly-launched nusto can show context for an in-flight claude
        // session without waiting for the next assistant turn.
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
            at: projectsURL,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        // Only walk the most recently modified handful — older sessions
        // are probably from finished claude runs and won't match any live pane.
        var candidates: [(URL, Date)] = []
        for case let url as URL in enumerator {
            guard url.pathExtension == "jsonl",
                  let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  v.isRegularFile == true else { continue }
            candidates.append((url, v.contentModificationDate ?? .distantPast))
        }
        let recent = candidates
            .sorted(by: { $0.1 > $1.1 })
            .prefix(8)
            .map(\.0)
        for url in recent {
            // Set offset to file end -1 page so we re-read the most recent
            // turn (so the bar isn't blank until the next turn happens).
            // Actually simpler: pretend we've seen nothing, but only read
            // the LAST few lines on bootstrap to avoid reprocessing whole
            // long histories.
            tailScan(url: url, lines: 12)
        }
    }

    /// Reads the last `n` lines of a file and feeds matching usage events
    /// to the relevant pane's store. Used at bootstrap so the context bar
    /// reflects the in-flight session immediately.
    private func tailScan(url: URL, lines n: Int) {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            byteOffsets[url] = UInt64(0)
            return
        }
        let allLines = text.components(separatedBy: "\n").filter { !$0.isEmpty }
        for line in allLines.suffix(n) { processLine(line) }
        byteOffsets[url] = UInt64(data.count)
    }

    // MARK: - FSEvent handling

    private func handleEvents(urls: [URL]) {
        for url in urls {
            guard url.pathExtension == "jsonl" else { continue }
            readNewBytes(at: url)
        }
    }

    private func readNewBytes(at url: URL) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            byteOffsets[url] = nil
            return
        }
        defer { try? handle.close() }
        let prevOffset = byteOffsets[url] ?? 0
        do {
            try handle.seek(toOffset: prevOffset)
        } catch {
            // File rotated / shrank → reset.
            byteOffsets[url] = 0
            return
        }
        let fresh = handle.availableData
        guard !fresh.isEmpty else { return }
        byteOffsets[url] = prevOffset + UInt64(fresh.count)

        guard let text = String(data: fresh, encoding: .utf8) else { return }
        for line in text.components(separatedBy: "\n") where !line.isEmpty {
            processLine(line)
        }
    }

    // MARK: - Parse + dispatch

    /// Parses one JSONL line.
    ///
    /// `type == "assistant"` lines carry token usage (fills the context bar)
    /// and may contain Task tool_use blocks (subagent dispatches).
    /// `type == "user"` lines may contain tool_result blocks (subagent results).
    /// Everything else is ignored.
    private func processLine(_ line: String) {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String,
              let cwd = obj["cwd"] as? String
        else { return }

        let message = obj["message"] as? [String: Any] ?? [:]

        if type == "assistant" {
            // --- Usage (context bar) ---
            if let usage = message["usage"] as? [String: Any] {
                let event = StreamEvent.usage(.init(
                    inputTokens: usage["input_tokens"] as? Int ?? 0,
                    outputTokens: usage["output_tokens"] as? Int ?? 0,
                    cacheCreationInputTokens: usage["cache_creation_input_tokens"] as? Int ?? 0,
                    cacheReadInputTokens: usage["cache_read_input_tokens"] as? Int ?? 0
                ))
                let model = message["model"] as? String

                // Push the model to the registry's claude-wide default whenever
                // we see one — even if no live pane currently matches this cwd.
                // Lets a brand-new claude pane in a different cwd inherit "the
                // model the user most recently used with claude" before its own
                // first turn lands.
                if let model {
                    registry.claudeDefaultModel = model
                }

                for paneId in panesMatching(cwd: cwd) {
                    let store = storeProvider(paneId)
                    store.applyClaudeModelContextWindow(modelId: model)
                    store.ingest(event)
                    if let model {
                        registry.setModel(model, for: paneId)
                    }
                }
            }

            // --- Subagent dispatches (Task tool_use in message.content[]) ---
            let content = message["content"] as? [[String: Any]] ?? []
            let matchedPanes = panesMatching(cwd: cwd)
            for item in content {
                guard item["type"] as? String == "tool_use",
                      item["name"] as? String == "Task",
                      let id = item["id"] as? String,
                      let input = item["input"] as? [String: Any]
                else { continue }
                let subagentType = input["subagent_type"] as? String ?? ""
                let descriptionRaw = input["description"] as? String ?? ""
                let firstLine = descriptionRaw.split(separator: "\n").first.map(String.init) ?? ""
                let description = String(firstLine.prefix(120))
                let modelOverrideRaw = input["model"] as? String
                let modelOverride: String? = (modelOverrideRaw?.isEmpty ?? true) ? nil : modelOverrideRaw
                let ts = (obj["timestamp"] as? String).flatMap {
                    ISO8601DateFormatter().date(from: $0)
                } ?? Date()
                let dispatch = SubagentDispatch(
                    id: id,
                    subagentType: subagentType,
                    modelOverride: modelOverride,
                    description: description,
                    prompt: input["prompt"] as? String ?? "",
                    timestamp: ts
                )
                for paneId in matchedPanes {
                    let parentLabel = registry.aiModelByPaneId[paneId]
                        .map(PaneFooterBar.prettyModel)
                    subagentStoreProvider(paneId).ingestDispatch(dispatch, parentModelLabel: parentLabel)
                }
            }
        } else if type == "user" {
            // --- Subagent results (tool_result in message.content[]) ---
            let msgContent = message["content"] as? [[String: Any]] ?? []
            let matchedPanes = panesMatching(cwd: cwd)
            guard !matchedPanes.isEmpty else { return }
            for item in msgContent {
                guard item["type"] as? String == "tool_result",
                      let id = item["tool_use_id"] as? String
                else { continue }
                let isError = item["is_error"] as? Bool ?? false
                let ts = (obj["timestamp"] as? String).flatMap {
                    ISO8601DateFormatter().date(from: $0)
                } ?? Date()
                let result = SubagentResult(id: id, isError: isError, timestamp: ts)
                for paneId in matchedPanes {
                    subagentStoreProvider(paneId).ingestResult(result)
                }
            }
        }
    }

    /// Returns every registered pane whose AI cwd matches the transcript's
    /// cwd. Typically zero or one, but two concurrent claude sessions in
    /// the same project cwd is legal and updates both.
    private func panesMatching(cwd: String) -> [UUID] {
        registry.aiCwdByPaneId.compactMap { (paneId, paneCwd) in
            paneCwd == cwd ? paneId : nil
        }
    }
}
