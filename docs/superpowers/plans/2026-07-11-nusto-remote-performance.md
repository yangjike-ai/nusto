# Nusto Remote Performance Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Reduce Remote's per-second CPU and main-thread work while preserving its exact one-second list cadence, output-delta behavior, force refresh, request IDs, sequence numbers, and protocol payloads.

**Architecture:** Build one immutable process index per publish tick and query it for all panes. Copy Ghostty text on MainActor, then hand immutable strings to an actor that caches raw/normalized state and performs normalization away from the UI actor. Signposts prove which stage improved; the socket contract remains byte/sequence compatible at the model level.

**Tech Stack:** Swift actors, MainActor, Foundation process snapshot, Codable, OSLog signposts, XCTest

## Global Constraints

- Every publish tick still sends exactly one `session.list.replace`.
- Unchanged screen output remains omitted exactly as today; `phone.refresh.request` force-sends it.
- Do not change one-second cadence, `lastActiveAt`, request-id format, screen format, sequence behavior, or AI classification precedence.
- Ghostty text read/copy remains on MainActor unless separately proven safe.
- Five-session Remote-on freshness is at most one second; no stage may stall MainActor over 100 ms; mean CPU must meet the Gate 0-approved budget.
- After creating, deleting, or moving any Swift/test file, run `./scripts/regenerate-xcodeproj.sh` before the first `xcodebuild`; stage only that task's files plus `nusto.xcodeproj/project.pbxproj`.

---

## File structure

- Create `Sources/Remote/RemoteProcessIndex.swift`: one-build descendant/name index.
- Create `Sources/Remote/RemoteSnapshotProcessor.swift`: actor-owned raw/normalized cache and sequence state.
- Create `Sources/Remote/RemotePublishMetrics.swift`: stage signposts.
- Modify `Sources/Remote/RemoteProcessTree.swift`: retain live snapshot only; delegate detection to index.
- Modify `Sources/Remote/RemoteSessionRegistry.swift`: asynchronous per-tick capture and stable descriptor cache.
- Modify `Sources/Remote/RemoteScreenSnapshotter.swift`: MainActor text capture plus actor processing.
- Modify `Sources/Remote/RemoteController.swift`: await new APIs without changing event order.
- Test `Tests/RemoteTests/RemoteProcessIndexTests.swift`.
- Modify `Tests/RemoteTests/RemoteSessionRegistryTests.swift`.
- Modify `Tests/RemoteTests/RemoteScreenSnapshotterTests.swift`.
- Modify `Tests/RemoteTests/RemoteControllerTests.swift`.
- Create `docs/superpowers/evidence/2026-07-11-nusto-remote-profile.json`.

### Task 1: One process index per tick

**Files:**
- Create: `Sources/Remote/RemoteProcessIndex.swift`
- Modify: `Sources/Remote/RemoteProcessTree.swift`
- Modify: `Sources/Remote/RemoteSessionRegistry.swift`
- Test: `Tests/RemoteTests/RemoteProcessIndexTests.swift`
- Test: `Tests/RemoteTests/RemoteSessionRegistryTests.swift`

**Interfaces:**
- Produces: `RemoteProcessIndex.init(processes:)`
- Produces: `RemoteProcessIndex.detectAI(foregroundPID:) -> RemoteAIProcessKind?`
- Produces: `RemoteProcessSnapshotting.snapshotIndex() async -> RemoteProcessIndex`.
- Changes: `RemoteSessionRegistry.currentSessions() async -> [RemoteSessionDescriptor]`

- [ ] **Step 1: Write classification and build-count tests**

```swift
final class RemoteProcessIndexTests: XCTestCase {
    func testClaudeWinsWhenClaudeAndCodexAreDescendants() {
        let index = RemoteProcessIndex(processes: [
            ProcInfo(pid: 10, ppid: 1, name: "zsh"),
            ProcInfo(pid: 11, ppid: 10, name: "codex"),
            ProcInfo(pid: 12, ppid: 10, name: "claude")
        ])
        XCTAssertEqual(index.detectAI(foregroundPID: 10), .claude)
    }
}
```

In the registry test, inject an index factory that increments a counter, register five fake handles, call `await currentSessions()`, and assert the counter equals one.

- [ ] **Step 2: Run focused tests and confirm missing type/signature failures**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/RemoteProcessIndexTests -only-testing:nustoTests/RemoteSessionRegistryTests test`

Expected: FAIL because `RemoteProcessIndex` and async `currentSessions` do not exist.

- [ ] **Step 3: Implement immutable index**

```swift
struct ProcInfo: Equatable, Sendable {
    let pid: Int32
    let ppid: Int32
    let name: String
}

struct RemoteProcessIndex: Sendable {
    private let children: [Int32: [Int32]]
    private let names: [Int32: String]

    init(processes: [ProcInfo]) {
        var children: [Int32: [Int32]] = [:]
        var names: [Int32: String] = [:]
        for process in processes {
            children[process.ppid, default: []].append(process.pid)
            names[process.pid] = process.name.lowercased()
        }
        self.children = children
        self.names = names
    }

    func detectAI(foregroundPID: Int32?) -> RemoteAIProcessKind? {
        guard let foregroundPID else { return nil }
        var stack = [foregroundPID]
        var sawCodex = false
        while let pid = stack.popLast() {
            if names[pid] == "claude" { return .claude }
            if names[pid] == "codex" { sawCodex = true }
            stack.append(contentsOf: children[pid] ?? [])
        }
        return sawCodex ? .codex : nil
    }
}

protocol RemoteProcessSnapshotting: Sendable {
    func snapshotIndex() async -> RemoteProcessIndex
}

actor LiveRemoteProcessSnapshotter: RemoteProcessSnapshotting {
    func snapshotIndex() -> RemoteProcessIndex {
        RemoteProcessIndex(processes: RemoteProcessTree.liveSysctlSnapshot())
    }
}
```

Capture handle foreground PIDs/cwds on MainActor, await one nonisolated snapshot/index build, then map descriptors. Cache only stable title/workspace fields; do not cache `lastActiveAt`, cwd, or AI kind. Do not call sysctl or build an index inside the pane loop.

- [ ] **Step 4: Run Remote registry and protocol tests**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/RemoteProcessIndexTests -only-testing:nustoTests/RemoteSessionRegistryTests -only-testing:nustoTests/RemoteProtocolTests test`

Expected: PASS with Claude-over-Codex precedence unchanged.

- [ ] **Step 5: Commit process indexing**

```bash
git add Sources/Remote/RemoteProcessIndex.swift Sources/Remote/RemoteProcessTree.swift Sources/Remote/RemoteSessionRegistry.swift Tests/RemoteTests/RemoteProcessIndexTests.swift Tests/RemoteTests/RemoteSessionRegistryTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "perf: reuse one Remote process index per tick"
```

### Task 2: Raw-text fast path and off-MainActor normalization

**Files:**
- Create: `Sources/Remote/RemoteSnapshotProcessor.swift`
- Modify: `Sources/Remote/RemoteScreenSnapshotter.swift`
- Modify: `Sources/Remote/RemoteController.swift`
- Test: `Tests/RemoteTests/RemoteScreenSnapshotterTests.swift`
- Test: `Tests/RemoteTests/RemoteControllerTests.swift`

**Interfaces:**
- Produces: `RemoteSnapshotProcessor.process(sessionId:mode:raw:grid:force:) async -> RemoteScreenSnapshot?`
- Changes: `RemoteScreenSnapshotter.makeSnapshot(...) async -> RemoteScreenSnapshot?`

- [ ] **Step 1: Add behavior-locking tests**

```swift
func testUnchangedRawScreenSkipsNormalizer() async {
    let spy = LockedNormalizerSpy()
    let processor = RemoteSnapshotProcessor(normalize: spy.normalize)
    _ = await processor.process(sessionId: "pane_a", mode: .plainScreenReplace, raw: "same", grid: nil, force: false)
    _ = await processor.process(sessionId: "pane_a", mode: .plainScreenReplace, raw: "same", grid: nil, force: false)
    XCTAssertEqual(spy.callCount, 1)
}

private final class LockedNormalizerSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    var callCount: Int { lock.withLock { calls } }
    func normalize(_ value: String) -> String {
        lock.withLock { calls += 1 }
        return value
    }
}

func testDifferentRawWithSameNormalizedOutputDoesNotAdvanceSequence() async {
    let processor = RemoteSnapshotProcessor(normalize: { _ in "stable" })
    let first = await processor.process(sessionId: "pane_a", mode: .plainScreenReplace, raw: "a", grid: nil, force: false)
    let second = await processor.process(sessionId: "pane_a", mode: .plainScreenReplace, raw: "b", grid: nil, force: false)
    XCTAssertNotNil(first)
    XCTAssertNil(second)
}
```

- [ ] **Step 2: Run tests and confirm missing processor**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/RemoteScreenSnapshotterTests test`

Expected: FAIL because the actor does not exist.

- [ ] **Step 3: Implement actor-owned caches**

```swift
actor RemoteSnapshotProcessor {
    private struct Key: Hashable { let sessionId: String; let mode: RemoteScreenPublishMode }
    private var rawByKey: [Key: String] = [:]
    private var normalizedByKey: [Key: String] = [:]
    private var sequenceByKey: [Key: Int] = [:]
    private let normalize: @Sendable (String) -> String

    init(normalize: @escaping @Sendable (String) -> String = RemoteScreenSnapshotter.normalizeScrollback) {
        self.normalize = normalize
    }

    func process(sessionId: String, mode: RemoteScreenPublishMode, raw: String,
                 grid: (cols: Int, rows: Int)?, force: Bool) -> RemoteScreenSnapshot? {
        let key = Key(sessionId: sessionId, mode: mode)
        if !force, rawByKey[key] == raw { return nil }
        rawByKey[key] = raw
        let normalized = mode == .plainScreenReplace
            ? normalize(raw)
            : raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }
        if !force, normalizedByKey[key] == normalized { return nil }
        switch mode {
        case .plainAppend:
            guard normalized.count <= RemoteScreenSnapshotter.plainAppendTextLimit else { return nil }
            normalizedByKey[key] = normalized
            let seq = (sequenceByKey[key] ?? 0) + 1
            sequenceByKey[key] = seq
            return .plainAppend(RemoteSessionOutputAppend(
                sessionId: sessionId, seq: seq, stream: "system", text: normalized, style: "plain"
            ))
        case .plainScreenReplace:
            guard normalized.count <= RemoteScreenSnapshotter.screenReplaceDataLimit else { return nil }
            normalizedByKey[key] = normalized
            let seq = (sequenceByKey[key] ?? 0) + 1
            sequenceByKey[key] = seq
            return .screenReplace(RemoteSessionScreenReplace(
                sessionId: sessionId, seq: seq, format: .plain, data: normalized,
                cols: grid?.cols, rows: grid?.rows
            ))
        }
    }

    func prune(activeSessionIds: Set<String>) {
        rawByKey = rawByKey.filter { activeSessionIds.contains($0.key.sessionId) }
        normalizedByKey = normalizedByKey.filter { activeSessionIds.contains($0.key.sessionId) }
        sequenceByKey = sequenceByKey.filter { activeSessionIds.contains($0.key.sessionId) }
    }
}
```

`LockedNormalizerSpy` is a synchronous `@unchecked Sendable` test helper protected by `NSLock`. Mark `normalizeScrollback` `nonisolated`, add `Sendable` to `RemoteScreenPublishMode`, `RemoteAIProcessKind`, and outbound value types that cross into the actor. `RemoteScreenSnapshotter` calls `handle.visibleText/screenText/gridSize` first on MainActor, then awaits the actor. After every list build, await `prune(activeSessionIds:)`; add a closed-pane cache-count test.

- [ ] **Step 4: Lock wire semantics with existing tests**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/RemoteControllerTests -only-testing:nustoTests/RemoteScreenSnapshotterTests -only-testing:nustoTests/RemoteProtocolTests test`

Expected: PASS; every ordinary tick still contains `session.list.replace`, repeated screen output is absent, and force refresh sends it with the next sequence.

- [ ] **Step 5: Commit snapshot processing**

```bash
git add Sources/Remote/RemoteSnapshotProcessor.swift Sources/Remote/RemoteScreenSnapshotter.swift Sources/Remote/RemoteController.swift Tests/RemoteTests/RemoteScreenSnapshotterTests.swift Tests/RemoteTests/RemoteControllerTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "perf: cache Remote snapshot normalization"
```

### Task 3: Stage metrics and acceptance profile

**Files:**
- Create: `Sources/Remote/RemotePublishMetrics.swift`
- Modify: `Sources/Remote/RemoteController.swift`
- Create: `docs/superpowers/evidence/2026-07-11-nusto-remote-profile.json`

**Interfaces:**
- Produces signposts: `process_snapshot`, `process_index`, `ghostty_text_copy`, `normalize`, `encode`, `socket_send`.

- [ ] **Step 1: Wrap each publish stage with signposts**

```swift
enum RemotePublishStage: String, CaseIterable {
    case processSnapshot, processIndex, ghosttyTextCopy, normalize, encode, socketSend
}
```

Do not combine text-copy and normalization into one interval; the review decision depends on knowing whether Ghostty read itself is the MainActor bottleneck.

- [ ] **Step 2: Run the five-session profile**

Run:

```bash
mkdir -p .build/perf
PID="$(pgrep -n -x Nusto)"
xcrun xctrace record --template 'Time Profiler' --attach "$PID" --time-limit 60s --output .build/perf/nusto-remote.trace
for _ in {1..60}; do ps -p "$PID" -o %cpu=; sleep 1; done > .build/perf/nusto-remote-cpu.txt
```

In `PERFORMANCE_HARNESS`, `RemotePublishMetrics` also writes bounded stage durations and the fake socket's capture-to-send samples to `.build/perf/nusto-remote-stages.json`; production keeps only signposts. Parse that file for freshness p95 and the 60 CPU samples for arithmetic mean. Expected: screen-replace p95 within one second, no MainActor interval over 100 ms, and mean CPU at or below the Gate 0-approved budget.

- [ ] **Step 3: Store measured evidence**

```json
{
  "buildCommit": "measured commit SHA",
  "profile": "five-sessions-screen-replace-one-second",
  "wireContractTests": "pass",
  "freshnessP95MS": 0,
  "meanCPUPercent": 0,
  "mainThreadMaxStallMS": 0,
  "trace": ".build/perf/nusto-remote.trace"
}
```

Replace the zero values with measurements. A failing budget blocks cutover but does not authorize lowering cadence or changing protocol messages.

- [ ] **Step 4: Commit metrics and evidence**

```bash
git add Sources/Remote/RemotePublishMetrics.swift Sources/Remote/RemoteController.swift docs/superpowers/evidence/2026-07-11-nusto-remote-profile.json nusto.xcodeproj/project.pbxproj
git commit -m "perf: verify Remote publish budgets"
```
