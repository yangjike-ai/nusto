# Nusto Local Data Pipelines Performance Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Atlas, Context, and Quota event-driven and incremental without removing data, changing graph meaning, or weakening stale/error correctness.

**Architecture:** Each subsystem gets a pure event filter, an actor-owned I/O/compute boundary, and a narrow MainActor publication step. Atlas coalesces generations and fingerprints source files; Context keeps full history but moves transcript work off MainActor and replaces perpetual ticks with one-shot deadlines; Quota targets changed files with an mtime cache plus a 60-second correctness fallback.

**Tech Stack:** Swift actors, FSEvents, Foundation file metadata, Combine publication, XCTest, OSLog signposts

## Global Constraints

- Atlas node/edge semantics, thresholds, caps, and rendered graph quality do not change.
- Context bootstrap still reads the same transcripts and retains all current item/history semantics.
- Quota parsing schemas and latest-event precedence do not change.
- Background failures preserve the last trusted value and mark it stale; unknown is never rendered as idle.
- Atlas 300-node incremental work causes no MainActor stall over 100 ms.
- After creating, deleting, or moving any Swift/test file, run `./scripts/regenerate-xcodeproj.sh` before the first `xcodebuild`; stage only that task's files plus `nusto.xcodeproj/project.pbxproj`.

---

## File structure

- Create `Sources/Atlas/Memory/AtlasWatchFilter.swift`: canonical source-path filtering.
- Create `Sources/Atlas/Memory/AtlasSnapshotBuilder.swift`: actor-owned scan/embed/reference/edge build.
- Create `Sources/Atlas/Memory/AtlasRefreshCoordinator.swift`: debounce, single-flight, generation guard.
- Modify `Sources/Atlas/Memory/MemoryStore.swift`: final-snapshot publication only.
- Modify `Sources/Atlas/Memory/MemoryScanner.swift`: `MemoryScanning` conformance and fingerprints.
- Create `Tests/AtlasTests/AtlasWatchFilterTests.swift` and `AtlasRefreshCoordinatorTests.swift`.
- Create `Sources/Context/Streaming/TranscriptTailReader.swift` and `ClaudeTranscriptDeltaParser.swift`: actor-owned read/decode/token work and pure nested-schema parser.
- Create `Sources/Context/State/ContextStaleScheduler.swift`: one-shot deadline scheduling.
- Modify Claude/Codex scanners and `ContextInventoryStore.swift`.
- Create `Tests/ContextTests/TranscriptTailReaderTests.swift` and `ContextStaleSchedulerTests.swift`.
- Create `Sources/Quota/QuotaEventFilter.swift` and `QuotaSnapshotLoader.swift`.
- Modify `Sources/Quota/QuotaPoller.swift` and `Sources/Quota/CodexUsage.swift`.
- Create `Tests/QuotaTests/QuotaPollerTests.swift` and extend `CodexUsageReaderTests.swift`.
- Create `docs/superpowers/evidence/2026-07-11-nusto-local-pipelines-profile.json`.

### Task 1: Atlas path filter and single-flight generations

**Files:**
- Create: `Sources/Atlas/Memory/AtlasWatchFilter.swift`
- Create: `Sources/Atlas/Memory/AtlasRefreshCoordinator.swift`
- Modify: `Sources/Atlas/Memory/MemoryStore.swift`
- Test: `Tests/AtlasTests/AtlasWatchFilterTests.swift`
- Test: `Tests/AtlasTests/AtlasRefreshCoordinatorTests.swift`

**Interfaces:**
- Produces: `AtlasWatchFilter.shouldRefresh(changedPaths:scope:home:) -> Bool`
- Produces: `AtlasRefreshCoordinator.request(generation:operation:) async`

- [ ] **Step 1: Write path and burst tests**

```swift
func testTranscriptAppendDoesNotRefreshAtlas() {
    let changed = ["/Users/test/.claude/projects/x/session.jsonl"]
    XCTAssertFalse(AtlasWatchFilter.shouldRefresh(changedPaths: changed, scope: .defaultsLegacy,
                                                  home: URL(fileURLWithPath: "/Users/test")))
}

func testClaudeMemoryMarkdownRefreshesAtlas() {
    let changed = ["/Users/test/.claude/projects/x/memory/MEMORY.md"]
    XCTAssertTrue(AtlasWatchFilter.shouldRefresh(changedPaths: changed, scope: .defaultsLegacy,
                                                 home: URL(fileURLWithPath: "/Users/test")))
}
```

The coordinator test submits 100 requests while one operation is suspended and asserts exactly two executions: current plus one coalesced rerun.

- [ ] **Step 2: Run focused tests**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/AtlasWatchFilterTests -only-testing:nustoTests/AtlasRefreshCoordinatorTests test`

Expected: FAIL because the filter/coordinator are missing.

- [ ] **Step 3: Implement canonical filtering**

```swift
enum AtlasWatchFilter {
    static func shouldRefresh(changedPaths: [String], scope: AtlasScanInput, home: URL) -> Bool {
        let candidates = watchedRoots(scope: scope, home: home)
        return changedPaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path }.contains { changed in
            candidates.contains { root in
                changed == root || changed.hasPrefix(root + "/")
            } && !isClaudeTranscript(changed, scope: scope, home: home)
        }
    }

    private static func isClaudeTranscript(_ path: String, scope: AtlasScanInput, home: URL) -> Bool {
        if scope.isEnabled(.customPath), scope.customPathExtensions.contains("jsonl"),
           scope.customPaths.contains(where: { path.hasPrefix(URL(fileURLWithPath: $0).standardizedFileURL.path + "/") }) {
            return false
        }
        let projects = home.appendingPathComponent(".claude/projects").standardizedFileURL.path + "/"
        return path.hasPrefix(projects) && path.hasSuffix(".jsonl") && !path.contains("/memory/")
    }

    private static func watchedRoots(scope: AtlasScanInput, home: URL) -> [String] {
        var roots: [URL] = []
        if scope.isEnabled(.global) { roots.append(home.appendingPathComponent(".claude/CLAUDE.md")) }
        if scope.isEnabled(.autoMemory) { roots.append(home.appendingPathComponent(".claude/projects")) }
        if scope.isEnabled(.geminiMd) { roots.append(home.appendingPathComponent(".gemini")) }
        roots += scope.workspaceCwds.flatMap { cwd in
            let url = URL(fileURLWithPath: cwd, isDirectory: true)
            var files: [URL] = []
            if scope.isEnabled(.userClaudeMd) { files.append(url.appendingPathComponent("CLAUDE.md")) }
            if scope.isEnabled(.agentsMd) { files.append(url.appendingPathComponent("AGENTS.md")) }
            if scope.isEnabled(.geminiMd) { files.append(url.appendingPathComponent("GEMINI.md")) }
            if scope.isEnabled(.cursorRules) { files.append(url.appendingPathComponent(".cursor/rules")) }
            if scope.isEnabled(.aiderHistory) { files.append(url.appendingPathComponent(".aider.chat.history.md")) }
            return files
        }
        if scope.isEnabled(.obsidianVault), let vault = scope.obsidianVaultPath {
            roots.append(URL(fileURLWithPath: vault, isDirectory: true))
        }
        if scope.isEnabled(.customPath) {
            roots += scope.customPaths.map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
        return roots.map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
    }
}
```

`watchedRoots` includes enabled global/auto-memory files, workspace `CLAUDE.md`/`AGENTS.md`/`GEMINI.md`, and configured vault/custom roots. Resolve roots when scope changes, not in view bodies. Custom paths continue honoring `customPathExtensions`, including JSONL when explicitly configured. Tests cover disabled sources, symlink roots, and parent-directory FSEvents.

- [ ] **Step 4: Implement generation-safe coalescing**

```swift
actor AtlasRefreshCoordinator {
    private var running = false
    private var rerunRequested = false
    private let debounce: Duration = .milliseconds(300)

    func request(operation: @escaping @Sendable () async -> Void) async {
        if running { rerunRequested = true; return }
        running = true
        repeat {
            rerunRequested = false
            try? await Task.sleep(for: debounce)
            await operation()
        } while rerunRequested
        running = false
    }
}
```

`MemoryStore` increments a scope generation, captures it before build, and publishes only when the completed generation still equals the current one.

- [ ] **Step 5: Run Atlas tests and commit**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/AtlasWatchFilterTests -only-testing:nustoTests/AtlasRefreshCoordinatorTests -only-testing:nustoTests/MemoryScannerTests test`

Expected: PASS.

```bash
git add Sources/Atlas/Memory/AtlasWatchFilter.swift Sources/Atlas/Memory/AtlasRefreshCoordinator.swift Sources/Atlas/Memory/MemoryStore.swift Tests/AtlasTests/AtlasWatchFilterTests.swift Tests/AtlasTests/AtlasRefreshCoordinatorTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "perf: filter and coalesce Atlas refreshes"
```

### Task 2: Atlas incremental snapshot builder

**Files:**
- Create: `Sources/Atlas/Memory/AtlasSnapshotBuilder.swift`
- Modify: `Sources/Atlas/Memory/MemoryScanner.swift`
- Modify: `Sources/Atlas/Memory/MemoryStore.swift`
- Test: `Tests/AtlasTests/AtlasSnapshotBuilderTests.swift`

**Interfaces:**
- Produces: `AtlasSnapshot { nodes, edges, fingerprints, referencesByNode }`.
- Produces: `AtlasSnapshotBuilder.build(scope:previous:) async throws -> AtlasSnapshot`.

- [ ] **Step 1: Lock semantic equivalence in a fixture test**

Build a three-file fixture with one explicit reference and one similarity edge. Run a full build, modify one file, run an incremental build, and assert the resulting `nodes` and `edges` equal a fresh full rebuild.

- [ ] **Step 2: Run the test and confirm missing builder**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/AtlasSnapshotBuilderTests test`

Expected: FAIL because `AtlasSnapshotBuilder` is missing.

- [ ] **Step 3: Add explicit dependency protocols and snapshot value**

```swift
protocol MemoryScanning: Sendable {
    func scan(scope: AtlasScanInput) async throws -> [MemoryNode]
}

struct AtlasSnapshot: Sendable {
    let nodes: [MemoryNode]
    let edges: [MemoryEdge]
    let fingerprints: [String: String]
    let referencesByNode: [UUID: [String]]
}
```

Add `Sendable` to `AtlasScanInput`, `MemorySource`, `MemoryNode`, `MemoryEdge`, and their value-only nested types. Fingerprint source bytes with SHA-256. Reuse embeddings and parsed references only when the file fingerprint and node identity match. Rebuild similarity/explicit edges with the same current threshold and cap rules so incremental output equals full output.

- [ ] **Step 4: Publish once on MainActor**

`MemoryStore.refresh` awaits the builder and computes initial layout off actor as today. Replace the four published collections with one `@Published private(set) var viewSnapshot: AtlasViewSnapshot`; keep `nodes`, `edges`, `adjacency`, and `edgesByNode` as read-only computed compatibility accessors. One assignment publishes the reconciled result. Preserve the last trusted snapshot and publish stale context on failure.

- [ ] **Step 5: Run all Atlas semantic tests and commit**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test`

Expected: PASS with unchanged node/edge results.

```bash
git add Sources/Atlas/Memory/AtlasSnapshotBuilder.swift Sources/Atlas/Memory/MemoryScanner.swift Sources/Atlas/Memory/MemoryStore.swift Tests/AtlasTests/AtlasSnapshotBuilderTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "perf: build Atlas snapshots incrementally"
```

### Task 3: Context background parsing and one-shot stale deadline

**Files:**
- Create: `Sources/Context/Streaming/TranscriptTailReader.swift`
- Create: `Sources/Context/Streaming/ClaudeTranscriptDeltaParser.swift`
- Create: `Sources/Context/State/ContextStaleScheduler.swift`
- Modify: `Sources/Context/Streaming/ClaudeTranscriptScanner.swift`
- Modify: `Sources/Context/Streaming/CodexRolloutScanner.swift`
- Modify: `Sources/Context/State/ContextInventoryStore.swift`
- Test: `Tests/ContextTests/TranscriptTailReaderTests.swift`
- Test: `Tests/ContextTests/ContextStaleSchedulerTests.swift`

**Interfaces:**
- Produces: `TranscriptTailReader.readClaude(url:offset:remainder:) async throws -> TranscriptDelta`.
- Produces: `ContextStaleScheduler.schedule(after:markStale:)` and `cancel()`.

- [ ] **Step 1: Add a real nested-transcript fixture test**

```swift
func testBackgroundReaderMatchesCurrentClaudeEventSequence() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
    let line = #"{"type":"assistant","cwd":"/tmp/p","message":{"model":"claude","content":[{"type":"tool_use","id":"tool_1","name":"Read","input":{"path":"/tmp/a"}}],"usage":{"input_tokens":10,"output_tokens":2,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}"#
    try Data((line + "\n").utf8).write(to: url)
    let delta = try await TranscriptTailReader().readClaude(url: url, offset: 0, remainder: Data())
    XCTAssertEqual(delta.records[0].events.count, 2)
    guard case .toolUse(let tool) = delta.records[0].events[1] else { return XCTFail("expected tool use") }
    XCTAssertEqual(tool.name, "Read")
    XCTAssertGreaterThan(tool.inputTokens, 0)
}
```

- [ ] **Step 2: Run Context tests and observe missing reader**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/TranscriptTailReaderTests -only-testing:nustoTests/ContextStaleSchedulerTests test`

Expected: FAIL because the reader/scheduler are missing.

- [ ] **Step 3: Add Sendable delta and actor reader**

```swift
struct ClaudeTranscriptRecord: Sendable {
    let cwd: String
    let model: String?
    let timestamp: Date
    let sessionStem: String
    let isSidechain: Bool
    let events: [StreamEvent]
    let marksBusy: Bool?
}

struct TranscriptDelta: Sendable {
    let nextOffset: UInt64
    let remainder: Data
    let records: [ClaudeTranscriptRecord]
}

actor TranscriptTailReader {
    func readClaude(url: URL, offset: UInt64, remainder: Data) throws -> TranscriptDelta {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)
        let fresh = try handle.readToEnd() ?? Data()
        return try ClaudeTranscriptDeltaParser.parse(
            data: remainder + fresh, fileURL: url, physicalOffset: offset
        )
    }
}
```

The parser consumes only complete newline-terminated records, returns the trailing partial line in `remainder`, and advances `nextOffset` by newly consumed physical bytes only. Add a split-JSON-line test proving the first append emits no record and the second emits exactly one. Add `Sendable` to `StreamEvent`, all nested values, `SubagentDispatch`, and `SubagentResult`. Preserve cwd/model/default-model/timestamp/session-stem/turn key, sidechain exclusion, subagent dispatch/result, busy transitions, and session-boundary tests. Keep pane matching/store mutation on MainActor.

- [ ] **Step 4: Replace the perpetual one-Hz task**

```swift
@MainActor
final class ContextStaleScheduler {
    private var task: Task<Void, Never>?
    func schedule(after duration: Duration = .seconds(5), markStale: @escaping @MainActor () -> Void) {
        task?.cancel()
        task = Task {
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            markStale()
        }
    }
    func cancel() { task?.cancel(); task = nil }
}
```

New usage cancels/reschedules one deadline. The store publishes once when stale changes; idle panes have no repeating task. Maintain category totals incrementally while retaining `allItems`.

- [ ] **Step 5: Run Context suite and commit**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test`

Expected: PASS; event order and totals match current behavior.

```bash
git add Sources/Context/Streaming/TranscriptTailReader.swift Sources/Context/Streaming/ClaudeTranscriptDeltaParser.swift Sources/Context/State/ContextStaleScheduler.swift Sources/Context/Streaming/ClaudeTranscriptScanner.swift Sources/Context/Streaming/CodexRolloutScanner.swift Sources/Context/State/ContextInventoryStore.swift Tests/ContextTests/TranscriptTailReaderTests.swift Tests/ContextTests/ContextStaleSchedulerTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "perf: move Context parsing off the main actor"
```

### Task 4: Quota targeted events and mtime cache

**Files:**
- Create: `Sources/Quota/QuotaEventFilter.swift`
- Create: `Sources/Quota/QuotaSnapshotLoader.swift`
- Modify: `Sources/Quota/QuotaPoller.swift`
- Modify: `Sources/Quota/CodexUsage.swift`
- Test: `Tests/QuotaTests/QuotaPollerTests.swift`
- Test: `Tests/QuotaTests/CodexUsageReaderTests.swift`

**Interfaces:**
- Produces: `QuotaEventFilter.relevantURLs(from:) -> [URL]`.
- Produces: `QuotaSnapshotLoader.load(changedURLs:forceFullScan:) async -> QuotaLoadResult`.

- [ ] **Step 1: Write event/cache tests**

Test that an unrelated `/tmp/example` event performs no load, `/tmp/nusto-rl.json` does, unchanged rollout mtime does not reparse, and the 60-second forced scan repairs a deliberately missed event.

- [ ] **Step 2: Run focused tests**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/QuotaPollerTests -only-testing:nustoTests/CodexUsageReaderTests test`

Expected: FAIL because filtering/caching is missing.

- [ ] **Step 3: Add exact path filter**

```swift
enum QuotaEventFilter {
    static func isRelevant(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return url.path == "/tmp/nusto-rl.json"
            || url.path == "/tmp/open-island-rl.json"
            || (name.hasPrefix("rollout-") && name.hasSuffix(".jsonl"))
    }
}
```

Enable file-event paths in FSEvents. If an atomic replace reports only a parent directory, mark the cache uncertain and rely on the bounded 60-second full scan.

- [ ] **Step 4: Load off MainActor and publish semantic changes only**

`QuotaSnapshotLoader` stores candidate URL plus modification date and parsed value in actor state. `QuotaPoller` awaits it, compares quota semantics excluding capture time, and publishes only when the quota value changes; expose last-check time separately if an existing UI consumes it.

Use an explicit result so failure cannot look idle:

```swift
enum QuotaLoadResult: Sendable {
    case unchanged
    case value(QuotaSnapshot)
    case unavailable
    case failed(message: String)
}
```

`.failed` retains the last trusted snapshot and publishes stale/error context; `.unavailable` is used only when the targeted sources are proven absent.

- [ ] **Step 5: Run Quota suite and commit**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test`

Expected: PASS.

```bash
git add Sources/Quota/QuotaEventFilter.swift Sources/Quota/QuotaSnapshotLoader.swift Sources/Quota/QuotaPoller.swift Sources/Quota/CodexUsage.swift Tests/QuotaTests/QuotaPollerTests.swift Tests/QuotaTests/CodexUsageReaderTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "perf: target Quota file refreshes"
```

### Task 5: Coalesce Ghostty app wakeups

**Files:**
- Create: `Sources/Terminal/GhosttyWakeupCoalescer.swift`
- Modify: `Sources/Terminal/GhosttyApp.swift`
- Test: `Tests/TerminalTests/GhosttyWakeupCoalescerTests.swift`

**Interfaces:**
- Produces: `GhosttyWakeupCoalescer.request()` with one scheduled tick per main run-loop turn.

- [ ] **Step 1: Write burst and reentrant tests**

Submit 100 requests before draining an injected scheduler and assert one tick. Make that tick request another wakeup and assert one additional tick occurs on the next drain, never recursively and never lost. Regenerate the Xcode project.

- [ ] **Step 2: Run the focused test**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/GhosttyWakeupCoalescerTests test`

Expected: FAIL because the coalescer is missing.

- [ ] **Step 3: Implement one-turn coalescing**

```swift
@MainActor
final class GhosttyWakeupCoalescer {
    typealias Scheduler = (@escaping @MainActor () -> Void) -> Void
    private var scheduled = false
    private let schedule: Scheduler
    private let tick: @MainActor () -> Void

    init(schedule: @escaping Scheduler = { work in DispatchQueue.main.async { work() } },
         tick: @escaping @MainActor () -> Void) {
        self.schedule = schedule
        self.tick = tick
    }

    func request() {
        guard !scheduled else { return }
        scheduled = true
        schedule { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.tick()
        }
    }
}
```

The C callback hops to MainActor and calls `request` instead of enqueuing `ghostty_app_tick` directly. Clearing the flag before `tick()` preserves a wakeup produced during the tick.

- [ ] **Step 4: Run terminal tests and commit**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test`

Expected: PASS; high-output smoke shows no missing output or delayed input.

```bash
git add Sources/Terminal/GhosttyWakeupCoalescer.swift Sources/Terminal/GhosttyApp.swift Tests/TerminalTests/GhosttyWakeupCoalescerTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "perf: coalesce Ghostty app wakeups"
```

### Task 6: Profile and store local-pipeline evidence

**Files:**
- Create: `docs/superpowers/evidence/2026-07-11-nusto-local-pipelines-profile.json`

- [ ] **Step 1: Measure three scenarios separately**

Run Atlas first scan and one changed-file event with 300 nodes, a large Claude tool-result append, and Quota idle for 120 seconds with unrelated `/tmp` churn. Capture Time Profiler traces for each.

- [ ] **Step 2: Record evidence**

```json
{
  "buildCommit": "measured commit SHA",
  "atlas": {"semanticTests": "pass", "maxMainThreadStallMS": 0, "burstBuildCount": 2},
  "context": {"eventSequenceTests": "pass", "perPaneIdleTicks": 0, "maxMainThreadStallMS": 0},
  "quota": {"unrelatedEventLoads": 0, "fallbackSeconds": 60, "duplicatePublications": 0},
  "traces": []
}
```

Replace measured zeros. Atlas fails if its MainActor stall exceeds 100 ms; any semantic mismatch fails the track.

- [ ] **Step 3: Commit evidence**

```bash
git add docs/superpowers/evidence/2026-07-11-nusto-local-pipelines-profile.json
git commit -m "perf: verify local data pipeline budgets"
```
