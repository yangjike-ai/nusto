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
    /// Per-session turn counter. Claude transcripts don't carry an
    /// explicit turn index; we increment on every user line that
    /// contains real text content (not just tool_result wrappers).
    /// Key: `<cwd>::<sessionFilenameStem>`.
    private var turnByKey: [String: Int] = [:]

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
        for url in recent { bootstrapScan(url: url) }
    }

    /// Reads the entire JSONL file end-to-end and feeds every event
    /// through `processLine`. Used at attach time so per-item content
    /// events backfill — `tailScan(lines: 12)` (the old approach) only
    /// worked for usage events because the last assistant turn carries
    /// cumulative usage; per-item events spread across the whole file.
    /// One-time cost per session file; subsequent FSEvents-driven
    /// incremental reads continue from EOF.
    private func bootstrapScan(url: URL) {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            byteOffsets[url] = UInt64(0)
            return
        }
        for line in text.components(separatedBy: "\n") where !line.isEmpty {
            processLine(line, url: url)
        }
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
            processLine(line, url: url)
        }
    }

    // MARK: - Parse + dispatch

    /// Parses one JSONL line.
    ///
    /// `type == "assistant"` lines carry token usage (fills the context
    /// bar), per-message content (text + tool_use blocks for the popover
    /// breakdown), and may contain Task tool_use blocks (subagent
    /// dispatches). `type == "user"` lines may contain plain text (real
    /// user prompts → bumps the turn counter) and tool_result blocks
    /// (subagent results + per-item ingestion).
    private func processLine(_ line: String, url: URL) {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String,
              let cwd = obj["cwd"] as? String
        else { return }

        // Skip subagent (Task tool) sidechain turns: they live in
        // `<session>/subagents/agent-*.jsonl` with the parent's cwd, so
        // they'd otherwise overwrite the parent pane's model/usage with the
        // sidechain runner (commonly Haiku 4.5). The parent transcript
        // already records Task dispatches + tool_results, which is what
        // SubagentRunStore feeds on.
        if obj["isSidechain"] as? Bool == true { return }

        let message = obj["message"] as? [String: Any] ?? [:]
        let timestamp = (obj["timestamp"] as? String).flatMap {
            ISO8601DateFormatter().date(from: $0)
        } ?? Date()
        let sessionStem = url.deletingPathExtension().lastPathComponent
        let turnKey = "\(cwd)::\(sessionStem)"
        let matchedPanes = panesMatching(cwd: cwd)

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
                if let model {
                    registry.claudeDefaultModel = model
                }

                for paneId in matchedPanes {
                    let store = storeProvider(paneId)
                    store.applyClaudeModelContextWindow(modelId: model)
                    store.ingest(event)
                    if let model {
                        registry.setModel(model, for: paneId)
                    }
                }
            }

            // --- Assistant content blocks ---
            let content = message["content"] as? [[String: Any]] ?? []
            let currentTurn = turnByKey[turnKey] ?? 0
            for item in content {
                guard let kind = item["type"] as? String else { continue }
                switch kind {
                case "text":
                    let text = item["text"] as? String ?? ""
                    guard !text.isEmpty else { continue }
                    let evt = StreamEvent.assistantText(.init(text: text, turnIndex: currentTurn))
                    for paneId in matchedPanes {
                        storeProvider(paneId).ingest(evt)
                    }
                case "tool_use":
                    guard let id = item["id"] as? String,
                          let name = item["name"] as? String,
                          let input = item["input"] as? [String: Any]
                    else { continue }
                    let strArgs: [String: String] = Dictionary(uniqueKeysWithValues:
                        input.compactMap { (k, v) -> (String, String)? in
                            if let s = v as? String { return (k, s) }
                            if let n = v as? NSNumber { return (k, n.stringValue) }
                            return nil
                        }
                    )
                    // Count the input JSON against the context budget too —
                    // the API request carries the args verbatim, so they
                    // consume tokens just like tool results do.
                    let inputTokens: Int = {
                        guard !input.isEmpty,
                              let data = try? JSONSerialization.data(
                                withJSONObject: input, options: [.sortedKeys]),
                              let json = String(data: data, encoding: .utf8)
                        else { return 0 }
                        return AnthropicTokenizerFFI.shared.count(json)
                    }()
                    let evt = StreamEvent.toolUse(.init(
                        name: name, arguments: strArgs, id: id, inputTokens: inputTokens
                    ))
                    for paneId in matchedPanes {
                        storeProvider(paneId).ingest(evt)
                    }

                    // Subagent dispatch (Task tool) — preserve existing routing.
                    if name == "Task" {
                        let subagentType = input["subagent_type"] as? String ?? ""
                        let descriptionRaw = input["description"] as? String ?? ""
                        let firstLine = descriptionRaw.split(separator: "\n").first.map(String.init) ?? ""
                        let description = String(firstLine.prefix(120))
                        let modelOverrideRaw = input["model"] as? String
                        let modelOverride: String? = (modelOverrideRaw?.isEmpty ?? true) ? nil : modelOverrideRaw
                        let dispatch = SubagentDispatch(
                            id: id,
                            subagentType: subagentType,
                            modelOverride: modelOverride,
                            description: description,
                            prompt: input["prompt"] as? String ?? "",
                            timestamp: timestamp
                        )
                        for paneId in matchedPanes {
                            let parentLabel = registry.aiModelByPaneId[paneId]
                                .map(PaneFooterBar.prettyModel)
                            subagentStoreProvider(paneId).ingestDispatch(dispatch, parentModelLabel: parentLabel)
                        }
                    }
                default:
                    continue
                }
            }
        } else if type == "user" {
            let msgContent = message["content"] as? [[String: Any]] ?? []
            // Decide: is this a real user prompt (text content), or only tool_results?
            let hasPlainText = msgContent.contains { item in
                (item["type"] as? String) == "text" && !((item["text"] as? String) ?? "").isEmpty
            }
            if hasPlainText {
                let nextTurn = (turnByKey[turnKey] ?? 0) + 1
                turnByKey[turnKey] = nextTurn
                for item in msgContent where (item["type"] as? String) == "text" {
                    let text = item["text"] as? String ?? ""
                    guard !text.isEmpty else { continue }
                    let evt = StreamEvent.userMessage(.init(text: text, turnIndex: nextTurn))
                    for paneId in matchedPanes {
                        storeProvider(paneId).ingest(evt)
                    }
                }
            }
            for item in msgContent {
                guard (item["type"] as? String) == "tool_result",
                      let id = item["tool_use_id"] as? String
                else { continue }
                let isError = item["is_error"] as? Bool ?? false
                let contentStr = (item["content"] as? String)
                    ?? (item["content"] as? [[String: Any]])?
                        .compactMap { $0["text"] as? String }
                        .joined(separator: "\n")
                    ?? ""
                let evt = StreamEvent.toolResult(.init(
                    toolUseId: id,
                    content: contentStr
                ))
                for paneId in matchedPanes {
                    storeProvider(paneId).ingest(evt)
                }
                let result = SubagentResult(id: id, isError: isError, timestamp: timestamp)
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
