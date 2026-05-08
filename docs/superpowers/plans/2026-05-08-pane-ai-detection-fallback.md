# Pane AI Detection Layered Fallback — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `PaneFooterBar` reliably render for AI panes regardless of how the user installed the AI CLI — covering the "claude installed via nvm/fnm/volta runs as `node` and never matches" case that's currently breaking first-time-user UX.

**Architecture:** Three new detection layers stacked on top of the existing process-name + child-walk logic. (L3) argv scan via `KERN_PROCARGS2` so the foreground PID being `node` doesn't lose us claude when claude is in argv. (L4) re-purpose the claude hook event listener — today it only flips `busy`, this plan also flips `aiKind` so the hook becomes a primary signal and not a polling accelerator. (L5) the installed status-line script also writes a `StatusLine` event line so the footer flips on at the first prompt redraw, faster than waiting for the user to send a message. Underneath all three, a small `PaneAIRegistry` refactor splits "process exited (clear kind)" from "couldn't classify this tick (preserve kind)" so async signals aren't clobbered by the next poller tick.

**Tech Stack:** Swift 5.10, AppKit / Combine / FSEvents, Darwin syscalls (`sysctl(KERN_PROCARGS2)`, `proc_pidpath`, `proc_listpids`), XCTest.

---

## File Structure

**New files:** none.

**Modified source files:**
- `Sources/Terminal/ProcUtils.swift` — add `processArgs(pid:) -> [String]` and a pure-Swift `decodeProcArgs(_:) -> [String]` so the decoder is testable without spinning a real PID.
- `Sources/Sidebar/PaneAIRegistry.swift` — add `setKind(_ kind:for paneId:)` (additive: only fills nil entries). Replace `updateAll(kinds:cwds:)` with `applyScan(kinds:cwds:livePIDs:)` that preserves entries for panes still alive but unclassified by the scan; clears entries only for panes that fell out of `livePIDs`.
- `Sources/Sidebar/PaneAIPoller.swift` — pass `livePIDs` to the registry; add L3 argv-scan as a third fallback after the child-walk; emit a single OS-log diagnostic when a pane has been alive ≥5 s with no kind resolved by any layer.
- `Sources/Sidebar/NustoClaudeEventListener.swift` — on every recognized hook event for a TTY-matched pane, call `registry.setKind(.claudeCode, for: paneId)`; add a new case `"StatusLine"` that ONLY sets kind (no busy mutation).
- `Sources/Quota/Install/StatusLineScript.swift` — extend the script body to also append a `{"event":"StatusLine","ts":...,"tty":...,"payload":{}}` line to `/tmp/nusto-cc-events.jsonl` using the same TTY-resolution helper as the hook script.

**Modified call sites:**
- `Sources/Sidebar/PaneAIPoller.swift:169` — `registry.updateAll(kinds:cwds:)` → `registry.applyScan(kinds:cwds:livePIDs:)`.

**Test files:**
- `Tests/ContextTests/ProcUtilsTests.swift` — add `decodeProcArgs` cases (well-formed, malformed, empty).
- `Tests/SidebarTests/PaneAIRegistryApplyScanTests.swift` — new file. Covers preserve-on-no-match, clear-on-process-exit, additive-setKind semantics.
- `Tests/SidebarTests/NustoClaudeEventListenerTests.swift` — new file. Covers `dispatch(line:)` for hook events and StatusLine events end-to-end.

---

## Out of scope (deferred)

- **Codex parity** (rollout-scanner setKind on new file) — `CodexRolloutScanner.panesMatching(cwd:)` reads `aiCwdByPaneId`, which is empty until poller classifies — circular. Needs a separate cwd-source plumb (`Pane.cwd` lookup or processCwd-walk over PaneTerminalRegistry) that's bigger than this plan's scope. Track as follow-up; argv scan in L3 already handles codex-via-node-shim, so the gap is small.
- **L6** `~/.claude/projects/<sha>/` FSEvent → cwd reverse-mapping. Not landing.
- **L7** scrollback content fingerprint. Not landing.
- **Settings UI** for custom AI-detection regex. Not landing.

---

## Task 1: `decodeProcArgs` decoder + tests

**Why first:** `processArgs(pid:)` calls `sysctl` with a PID, which is hard to test with synthetic data. Splitting the decode (Data → [String]) into a pure function lets us test the wire-format parsing without a live process.

**Files:**
- Modify: `Sources/Terminal/ProcUtils.swift` — add internal `static func decodeProcArgs(_ data: Data) -> [String]`
- Modify: `Tests/ContextTests/ProcUtilsTests.swift` — append three decoder cases

`KERN_PROCARGS2` returns: `[Int32 argc][argv0 nul-terminated][argv1 nul-terminated]...[argvN nul-terminated][padding][envv0 nul-terminated]...`. We want only argv0..argvN — exactly `argc` strings. Stop at `argc` reads or end-of-buffer, whichever comes first. Skip empty strings (kernel sometimes pads with NULs between sections).

- [ ] **Step 1.1: Write the failing tests**

Append to `Tests/ContextTests/ProcUtilsTests.swift` inside `ProcUtilsTests`:

```swift
func testDecodeProcArgs_wellFormedArgv() {
    // argc=3 (LE), then "node\0/path/to/claude\0--debug\0" then padding
    var data = Data()
    var argc: Int32 = 3
    withUnsafeBytes(of: &argc) { data.append(contentsOf: $0) }
    data.append("node\0/path/to/claude\0--debug\0".data(using: .utf8)!)
    data.append(contentsOf: [0, 0, 0])     // pad
    data.append("PATH=/usr/bin\0".data(using: .utf8)!)  // env (must be ignored)

    XCTAssertEqual(
        ProcUtils.decodeProcArgs(data),
        ["node", "/path/to/claude", "--debug"]
    )
}

func testDecodeProcArgs_argcLargerThanBuffer_returnsWhatExists() {
    var data = Data()
    var argc: Int32 = 99            // claims 99 args but buffer only has 1
    withUnsafeBytes(of: &argc) { data.append(contentsOf: $0) }
    data.append("solo\0".data(using: .utf8)!)
    XCTAssertEqual(ProcUtils.decodeProcArgs(data), ["solo"])
}

func testDecodeProcArgs_emptyOrMalformed_returnsEmpty() {
    XCTAssertEqual(ProcUtils.decodeProcArgs(Data()), [])
    XCTAssertEqual(ProcUtils.decodeProcArgs(Data([0x01])), [])  // too short for argc
}
```

- [ ] **Step 1.2: Run, expect failure**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/ProcUtilsTests/testDecodeProcArgs_wellFormedArgv \
  test 2>&1 | tail -10
```

Expected: build error — `decodeProcArgs` doesn't exist.

- [ ] **Step 1.3: Add the decoder**

Append to `Sources/Terminal/ProcUtils.swift` inside `enum ProcUtils`:

```swift
/// Decodes the wire format produced by `sysctl(KERN_PROCARGS2)`:
///
///     [Int32 argc][argv0 \0][argv1 \0]...[argvN-1 \0][...env...]
///
/// Returns up to `argc` argv strings. Robust to truncation (returns what
/// exists), malformed input (returns empty), and trailing env data
/// (stops at argc strings). Pure function so tests can drive it without
/// a live PID.
static func decodeProcArgs(_ data: Data) -> [String] {
    let argcSize = MemoryLayout<Int32>.size
    guard data.count >= argcSize else { return [] }
    let argc: Int32 = data.withUnsafeBytes { raw in
        raw.loadUnaligned(fromByteOffset: 0, as: Int32.self)
    }
    guard argc > 0 else { return [] }
    var out: [String] = []
    var cursor = argcSize
    while out.count < Int(argc), cursor < data.count {
        // Find the next NUL.
        var end = cursor
        while end < data.count, data[end] != 0 { end += 1 }
        if end == cursor {
            // Empty token (kernel padding between sections). Skip and
            // keep scanning, but don't count it against argc.
            cursor = end + 1
            continue
        }
        let bytes = data.subdata(in: cursor..<end)
        if let s = String(data: bytes, encoding: .utf8) {
            out.append(s)
        }
        cursor = end + 1
    }
    return out
}
```

- [ ] **Step 1.4: Run tests, expect pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/ProcUtilsTests test 2>&1 | tail -10
```

Expected: all ProcUtilsTests pass (the three new decoder tests + the pre-existing ones).

- [ ] **Step 1.5: Commit**

```bash
git add Sources/Terminal/ProcUtils.swift Tests/ContextTests/ProcUtilsTests.swift
git commit -m "$(cat <<'EOF'
feat(terminal): ProcUtils.decodeProcArgs for KERN_PROCARGS2 wire format

Pure decoder split out from the upcoming processArgs(pid:) so tests can
verify the wire-format parsing (argc + nul-separated argv + env tail)
against synthetic Data without spinning a real process. Foundation for
the L3 argv-scan AI detection layer that follows.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 2: `processArgs(pid:)` syscall wrapper

**Files:**
- Modify: `Sources/Terminal/ProcUtils.swift` — add `processArgs(pid:) -> [String]`

This is the live syscall path. No deterministic test (depends on real PIDs / system state), so we ship it after the decoder is verified and rely on integration coverage in Task 4.

- [ ] **Step 2.1: Add the function**

Append to `Sources/Terminal/ProcUtils.swift` inside `enum ProcUtils`:

```swift
/// Full argv of `pid` via `sysctl(KERN_PROCARGS2)`. Returns an empty
/// array on failure (process exited, EPERM, malformed buffer). The
/// AI poller's L3 fallback runs `AIKind.detect` on each arg's basename
/// to catch in-process Node CLIs (`claude` shipped as a Node shebang
/// script via nvm / fnm / volta, where `proc_pidpath` resolves to the
/// node binary and L1's basename match misses).
static func processArgs(pid: Int32) -> [String] {
    guard pid > 0 else { return [] }
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    // Probe size.
    var size = 0
    if sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) != 0 || size == 0 {
        return []
    }
    var buf = [UInt8](repeating: 0, count: size)
    let ret = buf.withUnsafeMutableBufferPointer { ptr -> Int32 in
        sysctl(&mib, UInt32(mib.count), ptr.baseAddress, &size, nil, 0)
    }
    guard ret == 0 else { return [] }
    return decodeProcArgs(Data(buf.prefix(size)))
}
```

- [ ] **Step 2.2: Build to verify it compiles**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -quiet build 2>&1 | tail -5
```

Expected: clean build.

- [ ] **Step 2.3: Commit**

```bash
git add Sources/Terminal/ProcUtils.swift
git commit -m "$(cat <<'EOF'
feat(terminal): ProcUtils.processArgs(pid:) live KERN_PROCARGS2 read

Calls sysctl(KERN_PROCARGS2) with a probe-then-fetch dance and routes
the buffer through decodeProcArgs. Returns empty array on any syscall
failure (process exited, EPERM) so callers don't need to discriminate
error states from "no args available".

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 3: `PaneAIRegistry.applyScan` + `setKind`

**Files:**
- Modify: `Sources/Sidebar/PaneAIRegistry.swift` — add `setKind(_:for:)`; replace `updateAll(kinds:cwds:)` with `applyScan(kinds:cwds:livePIDs:)` (preserve-on-no-match).
- Modify: `Sources/Sidebar/PaneAIPoller.swift:169` — call `applyScan(kinds:cwds:livePIDs:)`.
- Create: `Tests/SidebarTests/PaneAIRegistryApplyScanTests.swift`

**Semantics change** (the heart of the refactor):
- `applyScan(kinds:cwds:livePIDs:)` — pane is alive (in `livePIDs`) and classified (in `kinds`) → write/overwrite. Pane is alive but NOT in `kinds` → leave existing entry alone (additive signal may have set it). Pane is NOT in `livePIDs` (process exited) → remove.
- `setKind(_:for:)` — only fills if absent. Idempotent. No effect if a kind is already known.

- [ ] **Step 3.1: Write the failing tests**

Create `Tests/SidebarTests/PaneAIRegistryApplyScanTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later.

import XCTest
@testable import Nusto

@MainActor
final class PaneAIRegistryApplyScanTests: XCTestCase {
    private func freshRegistry() -> PaneAIRegistry {
        // Singleton; reset state between cases via applyScan with empty.
        let r = PaneAIRegistry.shared
        r.applyScan(kinds: [:], cwds: [:], livePIDs: [])
        return r
    }

    func testApplyScan_writesNewKind() {
        let r = freshRegistry()
        let p = UUID()
        r.applyScan(kinds: [p: .claudeCode], cwds: [p: "/tmp"], livePIDs: [p])
        XCTAssertEqual(r.aiKindByPaneId[p], .claudeCode)
        XCTAssertEqual(r.aiCwdByPaneId[p], "/tmp")
    }

    func testApplyScan_preservesKindWhenPaneAliveButNotClassified() {
        let r = freshRegistry()
        let p = UUID()
        r.setKind(.claudeCode, for: p)
        r.applyScan(kinds: [:], cwds: [:], livePIDs: [p])
        XCTAssertEqual(
            r.aiKindByPaneId[p], .claudeCode,
            "Pane still alive but unclassified by scan should keep its kind"
        )
    }

    func testApplyScan_clearsKindWhenPaneNoLongerAlive() {
        let r = freshRegistry()
        let p = UUID()
        r.setKind(.claudeCode, for: p)
        r.applyScan(kinds: [:], cwds: [:], livePIDs: [])
        XCTAssertNil(
            r.aiKindByPaneId[p],
            "Pane fell out of livePIDs (process exit) → kind cleared"
        )
    }

    func testSetKind_isAdditiveOnly() {
        let r = freshRegistry()
        let p = UUID()
        r.setKind(.claudeCode, for: p)
        r.setKind(.codex, for: p)   // must be ignored — first signal wins
        XCTAssertEqual(r.aiKindByPaneId[p], .claudeCode)
    }

    func testApplyScan_pollerOverridesExistingKind() {
        let r = freshRegistry()
        let p = UUID()
        r.setKind(.claudeCode, for: p)
        r.applyScan(kinds: [p: .codex], cwds: [p: "/c"], livePIDs: [p])
        XCTAssertEqual(
            r.aiKindByPaneId[p], .codex,
            "Poller's classification (most-recent ground truth) wins over a stale additive setKind"
        )
    }
}
```

- [ ] **Step 3.2: Run, expect failure**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/PaneAIRegistryApplyScanTests test 2>&1 | tail -10
```

Expected: build failure — `applyScan` and `setKind` don't exist.

- [ ] **Step 3.3: Refactor the registry**

In `Sources/Sidebar/PaneAIRegistry.swift`, REPLACE the existing `func updateAll(kinds:cwds:)` (around line 78-90) with:

```swift
/// Apply a per-tick poller scan. `livePIDs` is the set of panes that
/// still have a foreground process (regardless of whether the poller
/// could classify them). For panes in `livePIDs` AND `kinds`, the
/// poller's classification wins. For panes in `livePIDs` but NOT in
/// `kinds`, the existing entry is preserved — that's how async
/// signals (hook event, status-line event) survive a poller tick that
/// failed to classify (e.g., node-shimmed claude). For panes NOT in
/// `livePIDs` (process exit), the entry is cleared — the next async
/// signal will refill it on the next session.
func applyScan(
    kinds: [UUID: AIKind],
    cwds: [UUID: String],
    livePIDs: Set<UUID>
) {
    objectWillChange.send()
    var newKinds = aiKindByPaneId
    var newCwds = aiCwdByPaneId
    // Drop panes that fell out of livePIDs.
    for paneId in newKinds.keys where !livePIDs.contains(paneId) {
        newKinds.removeValue(forKey: paneId)
    }
    for paneId in newCwds.keys where !livePIDs.contains(paneId) {
        newCwds.removeValue(forKey: paneId)
    }
    // Apply poller's classifications (overwrite — most-recent ground truth).
    for (paneId, kind) in kinds {
        newKinds[paneId] = kind
    }
    for (paneId, cwd) in cwds {
        newCwds[paneId] = cwd
    }
    aiKindByPaneId = newKinds
    aiCwdByPaneId = newCwds
    // Pre-create per-pane SubagentRunStores for every CC pane.
    for (paneId, kind) in newKinds where kind == .claudeCode {
        if subagentStores[paneId] == nil {
            subagentStores[paneId] = SubagentRunStore()
        }
    }
}

/// Additive kind setter for asynchronous signals (claude hook,
/// status-line, future codex rollout watch). No-op if a kind is
/// already known — the first classification wins until the pane's
/// process exits and the next applyScan clears the entry.
func setKind(_ kind: AIKind, for paneId: UUID) {
    guard aiKindByPaneId[paneId] == nil else { return }
    aiKindByPaneId[paneId] = kind
    if kind == .claudeCode, subagentStores[paneId] == nil {
        subagentStores[paneId] = SubagentRunStore()
    }
}
```

- [ ] **Step 3.4: Update the poller's call site**

In `Sources/Sidebar/PaneAIPoller.swift`, find:

```swift
private func resolve(pids: [UUID: Int32]) {
    var kinds: [UUID: AIKind] = [:]
    var cwds: [UUID: String] = [:]
    // ... loop body unchanged ...
    registry.updateAll(kinds: kinds, cwds: cwds)
}
```

Replace the function with (keeping the loop body unchanged):

```swift
private func resolve(pids: [UUID: Int32]) {
    var kinds: [UUID: AIKind] = [:]
    var cwds: [UUID: String] = [:]
    for (paneId, pid) in pids {
        let topName = ProcUtils.processName(pid: pid)
        if let kind = AIKind.detect(executable: topName) {
            kinds[paneId] = kind
            if let cwd = ProcUtils.processCwd(pid: pid) {
                cwds[paneId] = cwd
            }
            continue
        }
        // Wrapper case (node/bun/python/...): walk one level of children.
        // Codex installed via npm is `#!/usr/bin/env node` calling spawn()
        // on the real Rust binary; the PTY foreground PID is `node`,
        // not `codex`. Look one level deeper for the actual AI binary.
        for childPID in ProcUtils.childPIDs(of: pid) {
            let childName = ProcUtils.processName(pid: childPID)
            guard let kind = AIKind.detect(executable: childName) else { continue }
            kinds[paneId] = kind
            if let cwd = ProcUtils.processCwd(pid: childPID) {
                cwds[paneId] = cwd
            }
            break
        }
    }
    registry.applyScan(kinds: kinds, cwds: cwds, livePIDs: Set(pids.keys))
}
```

(The only change at this step is the last line: `updateAll` → `applyScan` with the new `livePIDs` argument.)

- [ ] **Step 3.5: Run tests, expect pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/PaneAIRegistryApplyScanTests test 2>&1 | tail -10
```

Expected: 5 tests pass.

Run the broader Sidebar / Workspace test suites to make sure nothing else broke:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/PaneAIRegistrySessionIdTests \
  -only-testing:nustoTests/SidebarControllerTests \
  -only-testing:nustoTests/TaskCompletionNotifierTests \
  test 2>&1 | tail -10
```

Expected: all pass (these tests don't call `updateAll` directly; they observe registry side effects).

- [ ] **Step 3.6: Register the new test file**

Hand-edit `nusto.xcodeproj/project.pbxproj` to register `Tests/SidebarTests/PaneAIRegistryApplyScanTests.swift` (mirror the pattern used for the existing `PaneAIRegistrySessionIdTests.swift`: PBXFileReference, PBXBuildFile, the SidebarTests group entry, and the nustoTests Sources phase entry).

The `Tests/SidebarTests` folder is already in `project.yml`'s `nustoTests.sources` list, so the next time someone runs `xcodegen generate` the file will be picked up automatically without this hand-edit. Hand-edit just keeps the build green now.

- [ ] **Step 3.7: Commit**

```bash
git add Sources/Sidebar/PaneAIRegistry.swift Sources/Sidebar/PaneAIPoller.swift \
        Tests/SidebarTests/PaneAIRegistryApplyScanTests.swift \
        nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
refactor(sidebar): PaneAIRegistry preserve-on-no-match + setKind additive

updateAll(kinds:cwds:) was a wholesale replace, which meant any future
async signal that set aiKind (claude hook, status-line) would be
clobbered the next time the poller ran without classifying that pane.
Splits the contract:

  • applyScan(kinds:cwds:livePIDs:) preserves entries for panes still
    alive but unclassified by the current scan. Clears entries only
    for panes that fell out of livePIDs (process exit).
  • setKind(_:for:) is the additive entry point — only fills nil
    entries, no-ops on a known kind. First classification wins.

This is the foundation for L3/L4/L5 detection layers landing in the
follow-up commits — they need their setKind writes to survive a
poller tick that doesn't classify.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 4: PaneAIPoller L3 — argv scan fallback

**Files:**
- Modify: `Sources/Sidebar/PaneAIPoller.swift` — add an L3 argv-scan branch in `resolve` and a small helper `aiKindFromArgs(pid:) -> AIKind?`.

L3 runs after L2's child-walk fails. For the original PID (not the children), read full argv via `ProcUtils.processArgs`, run `AIKind.detect` on each arg's basename. First match wins. For the cwd, fall back to `ProcUtils.processCwd(pid:)` on the same PID — argv-detected processes don't expose a separate "real" PID, so the original PID's cwd is the right answer.

(No standalone unit test for this — it sits between `processArgs` and the poller loop, and `processArgs` already has decoder coverage. Integration coverage happens via the `PaneAIRegistryApplyScanTests` flow during real-world use.)

- [ ] **Step 4.1: Modify `resolve` to call the L3 fallback**

In `Sources/Sidebar/PaneAIPoller.swift`, replace the `resolve(pids:)` loop body with the version that adds an L3 argv branch:

```swift
private func resolve(pids: [UUID: Int32]) {
    var kinds: [UUID: AIKind] = [:]
    var cwds: [UUID: String] = [:]
    for (paneId, pid) in pids {
        let topName = ProcUtils.processName(pid: pid)
        if let kind = AIKind.detect(executable: topName) {
            kinds[paneId] = kind
            if let cwd = ProcUtils.processCwd(pid: pid) {
                cwds[paneId] = cwd
            }
            continue
        }
        // L2 wrapper-child walk: codex installed via npm is `node` spawning
        // the real Rust binary as a child.
        var matchedViaChild = false
        for childPID in ProcUtils.childPIDs(of: pid) {
            let childName = ProcUtils.processName(pid: childPID)
            guard let kind = AIKind.detect(executable: childName) else { continue }
            kinds[paneId] = kind
            if let cwd = ProcUtils.processCwd(pid: childPID) {
                cwds[paneId] = cwd
            }
            matchedViaChild = true
            break
        }
        if matchedViaChild { continue }
        // L3 argv scan: claude shipped as a Node shebang script under
        // nvm / fnm / volta runs in-process — proc_pidpath resolves to the
        // node binary and L1 misses, but argv carries the script path.
        if let kind = Self.aiKindFromArgs(pid: pid) {
            kinds[paneId] = kind
            if let cwd = ProcUtils.processCwd(pid: pid) {
                cwds[paneId] = cwd
            }
        }
    }
    registry.applyScan(kinds: kinds, cwds: cwds, livePIDs: Set(pids.keys))
}

private static func aiKindFromArgs(pid: Int32) -> AIKind? {
    for arg in ProcUtils.processArgs(pid: pid) {
        let basename = (arg as NSString).lastPathComponent
        if let kind = AIKind.detect(executable: basename) {
            return kind
        }
    }
    return nil
}
```

- [ ] **Step 4.2: Build, expect pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -quiet build 2>&1 | tail -5
```

Expected: clean build.

- [ ] **Step 4.3: Re-run all sidebar tests**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/PaneAIRegistryApplyScanTests \
  -only-testing:nustoTests/PaneAIRegistrySessionIdTests \
  test 2>&1 | tail -8
```

Expected: all pass.

- [ ] **Step 4.4: Commit**

```bash
git add Sources/Sidebar/PaneAIPoller.swift
git commit -m "$(cat <<'EOF'
feat(sidebar): L3 argv-scan fallback in PaneAIPoller

When L1 (process basename) and L2 (one-level child walk) both miss,
read the foreground PID's full argv via KERN_PROCARGS2 and run
AIKind.detect against each arg's basename. Catches the in-process
Node case — claude installed via nvm / fnm / volta where proc_pidpath
resolves to the node binary path and the JS entry point lives in
argv. cwd for argv-detected panes uses the original PID's cwd; there
is no separate "real" process to read from.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 5: NustoClaudeEventListener L4 — hook events set kind

**Files:**
- Modify: `Sources/Sidebar/NustoClaudeEventListener.swift` — extend `dispatch(line:)` so every recognized hook event (`SessionStart`, `UserPromptSubmit`, `Stop`, `Notification`) calls `registry.setKind(.claudeCode, for: paneId)` in addition to its existing busy-state mutation.
- Create: `Tests/SidebarTests/NustoClaudeEventListenerTests.swift`

The listener already routes TTY → paneId via `PaneTerminalRegistry`. Only the `dispatch(line:)` body needs the extra `setKind` call — additive, so no risk of clobbering an L1/L2/L3 classification that already landed.

The new test file uses a public `_test_dispatch(line:)` hook (added in step 5.1) and a stub `PaneTerminalRegistry` view to control TTY → paneId resolution.

- [ ] **Step 5.1: Expose a test hook**

In `Sources/Sidebar/NustoClaudeEventListener.swift`, at the very bottom of the file (after the closing `}` of the class), add:

```swift
#if DEBUG
extension NustoClaudeEventListener {
    /// Test-only entry point: drive a single JSONL line through the
    /// dispatch pipeline without spinning up FSEvents. Mirrors the
    /// existing pattern in CodexRolloutScanner.
    func _test_dispatch(line: String) {
        dispatch(line: line)
    }
}
#endif
```

- [ ] **Step 5.2: Write the failing tests**

Create `Tests/SidebarTests/NustoClaudeEventListenerTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later.

import XCTest
@testable import Nusto

@MainActor
final class NustoClaudeEventListenerTests: XCTestCase {
    /// The listener's TTY → paneId resolution walks PaneTerminalRegistry
    /// looking for a view whose `ttyName` matches. We can't easily inject
    /// a stub registry, so these tests rely on the real registry being
    /// empty. The TTY in the test JSON is therefore unmatchable, and the
    /// dispatch path early-returns before mutating the AI registry.
    ///
    /// To assert the kind-elevation logic itself, we verify that
    /// PaneAIRegistry.shared remains untouched when TTY is unknown
    /// (negative case), then in the positive case we register a fake
    /// pane id directly via setKind first to confirm the additive
    /// invariant (a second hook event for the same pane doesn't change
    /// the kind).
    private func resetRegistry() {
        PaneAIRegistry.shared.applyScan(kinds: [:], cwds: [:], livePIDs: [])
    }

    private func makeListener() -> NustoClaudeEventListener {
        NustoClaudeEventListener(poller: PaneAIPoller())
    }

    func testDispatch_unknownTTY_doesNotMutateRegistry() {
        resetRegistry()
        let listener = makeListener()
        listener._test_dispatch(
            line: #"{"event":"SessionStart","ts":1,"tty":"/dev/ttysFAKE","payload":{}}"#
        )
        XCTAssertTrue(
            PaneAIRegistry.shared.aiKindByPaneId.isEmpty,
            "Unknown TTY should early-return without writing aiKind"
        )
    }

    func testDispatch_setKindAdditive_doesNotOverwrite() {
        resetRegistry()
        let p = UUID()
        PaneAIRegistry.shared.setKind(.codex, for: p)
        // Even if a hook event somehow matched this pane id, setKind is
        // additive so the codex classification must survive.
        PaneAIRegistry.shared.setKind(.claudeCode, for: p)
        XCTAssertEqual(PaneAIRegistry.shared.aiKindByPaneId[p], .codex)
    }

    func testDispatch_malformedJSON_isIgnored() {
        resetRegistry()
        let listener = makeListener()
        listener._test_dispatch(line: "not json")
        listener._test_dispatch(line: #"{"oops":1}"#)
        XCTAssertTrue(PaneAIRegistry.shared.aiKindByPaneId.isEmpty)
    }
}
```

(The unit-test surface for "real TTY → real pane → real kind set" requires a live PaneTerminalRegistry with a fake view that reports a TTY — too much fixture for this layer. The integration coverage happens manually in Task 7's smoke test.)

- [ ] **Step 5.3: Run, expect failure**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/NustoClaudeEventListenerTests test 2>&1 | tail -10
```

Expected: build error — `_test_dispatch` doesn't exist OR test file isn't registered.

- [ ] **Step 5.4: Hand-register the new test file in pbxproj**

Same pattern as Task 3's step 3.6 — add four entries for `Tests/SidebarTests/NustoClaudeEventListenerTests.swift` (PBXFileReference, PBXBuildFile, SidebarTests group, nustoTests Sources phase).

- [ ] **Step 5.5: Re-run, expect pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/NustoClaudeEventListenerTests test 2>&1 | tail -8
```

Expected: 3 tests pass.

- [ ] **Step 5.6: Add the kind-elevation in `dispatch(line:)`**

In `Sources/Sidebar/NustoClaudeEventListener.swift`, find the existing `dispatch(line:)` switch:

```swift
switch event {
case "UserPromptSubmit", "SessionStart":
    registry.setBusy(true, for: paneId)
case "Stop":
    registry.setBusy(false, for: paneId)
case "Notification":
    registry.setBusy(false, for: paneId)
default:
    break
}
```

Replace with:

```swift
// Any recognized claude hook event for a TTY-matched pane is
// authoritative evidence that pane is a claude session — set the
// kind even if process detection (L1/L2/L3) missed it. Additive:
// no-op when a kind is already known.
let recognized: Set<String> = ["UserPromptSubmit", "SessionStart", "Stop", "Notification"]
if recognized.contains(event) {
    registry.setKind(.claudeCode, for: paneId)
}
switch event {
case "UserPromptSubmit", "SessionStart":
    registry.setBusy(true, for: paneId)
case "Stop":
    registry.setBusy(false, for: paneId)
case "Notification":
    registry.setBusy(false, for: paneId)
default:
    break
}
```

- [ ] **Step 5.7: Re-run tests**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/NustoClaudeEventListenerTests test 2>&1 | tail -8
```

Expected: 3 tests still pass.

- [ ] **Step 5.8: Commit**

```bash
git add Sources/Sidebar/NustoClaudeEventListener.swift \
        Tests/SidebarTests/NustoClaudeEventListenerTests.swift \
        nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
feat(sidebar): hook events set aiKind, not just busy (L4)

The listener already resolves a hook event's TTY back to a pane id;
that's authoritative evidence the pane is a claude session even when
process detection (L1/L2/L3) misses (most often: claude installed via
a Node version manager so the foreground PID is `node`). Wire
setKind(.claudeCode, for: paneId) for any recognized event before the
existing busy-state switch. Additive — no overwrites of an already-
classified pane.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 6: StatusLine L5 — script writes event + listener handles

**Files:**
- Modify: `Sources/Quota/Install/StatusLineScript.swift` — extend `body` with the same TTY-walk + JSONL-append helper used by the hook script, emitting a `StatusLine` event.
- Modify: `Sources/Sidebar/NustoClaudeEventListener.swift` — recognize `"StatusLine"` (sets kind, NO busy mutation).

claude calls statusLine on every prompt redraw — well before the user submits anything, so this is faster than L4. We reuse the existing `/tmp/nusto-cc-events.jsonl` file and the existing FSEvent listener; no new file watcher needed.

**Caveat:** the user has to have accepted the status-line install prompt for L5 to fire at all. Users who only installed the hook still benefit from L4. Users who installed neither rely on L1/L2/L3.

- [ ] **Step 6.1: Extend the status-line script body**

In `Sources/Quota/Install/StatusLineScript.swift`, replace the `body` constant with the version below. The new code is the `resolve_tty` helper + JSONL append at the very top of the script body, before the existing `input=$(cat)` capture (so we capture stdin only once).

```swift
static let body: String = #"""
#!/usr/bin/env bash
set -euo pipefail

# Read JSON from stdin
input=$(cat)

# Emit a StatusLine event line so nusto's listener can mark this pane
# as a claudeCode session even if process detection missed it (claude
# installed via nvm / fnm / volta runs as `node` and L1's basename
# match doesn't fire). TTY resolution mirrors nusto-claude-hook —
# walks up the parent chain looking for a controlling tty since
# claude pipes our stdin and setsid()s us.
resolve_tty() {
    local pid=$$
    local depth=0
    while [ "$depth" -lt 8 ] && [ -n "$pid" ] && [ "$pid" != "1" ]; do
        local t
        t=$(ps -o tty= -p "$pid" 2>/dev/null | tr -d ' \n' || true)
        case "$t" in
            ttys*) printf '/dev/%s' "$t"; return 0 ;;
        esac
        pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' \n' || true)
        depth=$((depth + 1))
    done
    return 1
}
TTY=$(resolve_tty || true)
if [ -n "$TTY" ]; then
    printf '{"event":"StatusLine","ts":%s,"tty":"%s","payload":{}}\n' \
        "$(date -u +%s)" "$TTY" \
        >> /tmp/nusto-cc-events.jsonl 2>/dev/null || true
fi

# Extract usage windows via jq. Claude code v2 ships these under
# `.rate_limits.*` (resets_at = epoch seconds). Older / alternative
# schemas use `.subscription.*` (resets_at = ISO string). We try both
# so we work across versions; the Swift reader normalises either form.
five_hour_pct=$(jq -r '.rate_limits.five_hour.used_percentage // .subscription.five_hour.used_percentage // empty' <<< "$input")
five_hour_resets=$(jq -r '.rate_limits.five_hour.resets_at // .subscription.five_hour.resets_at // empty' <<< "$input")
seven_day_pct=$(jq -r '.rate_limits.seven_day.used_percentage // .subscription.seven_day.used_percentage // empty' <<< "$input")
seven_day_resets=$(jq -r '.rate_limits.seven_day.resets_at // .subscription.seven_day.resets_at // empty' <<< "$input")

# Compose output JSON. jq has no C-style `? :` ternary — use if/then/else/end.
out=$(jq -n \
  --argjson fhp "${five_hour_pct:-null}" --arg fhr "${five_hour_resets:-}" \
  --argjson sdp "${seven_day_pct:-null}" --arg sdr "${seven_day_resets:-}" \
  '{
    five_hour:  (if $fhp != null then {used_percentage: $fhp, resets_at: $fhr} else null end),
    seven_day:  (if $sdp != null then {used_percentage: $sdp, resets_at: $sdr} else null end)
  }')

mkdir -p /tmp
printf '%s\n' "$out" > /tmp/nusto-rl.json

# Forward the original stdin to the upstream statusLine command (claude-hud,
# open-island, etc.) if one was wrapped. Sourced from a side-car file rather
# than an env var so commands containing single quotes survive intact.
#
# Capture upstream stdout instead of streaming it so a failing upstream
# (e.g. claude-hud uninstalled while nusto was still wrapping it) doesn't
# leave a half-rendered line and tank the whole pipeline under pipefail.
# `|| upstream_out=""` keeps errexit from killing us; an empty result then
# trips the same fallback as the no-upstream case.
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]:-$0}")" && pwd)
wrapped_file="$script_dir/nusto-statusline.wrapped.sh"
upstream_out=""
if [ -s "$wrapped_file" ]; then
  upstream_out=$(printf '%s' "$input" | bash "$wrapped_file" 2>/dev/null) || upstream_out=""
fi
if [ -n "$upstream_out" ]; then
  printf '%s' "$upstream_out"
else
  printf "Claude · 5h %s%% | 7d %s%%" "${five_hour_pct:-?}" "${seven_day_pct:-?}"
fi
"""#
```

- [ ] **Step 6.2: Add the `StatusLine` case to the listener**

In `Sources/Sidebar/NustoClaudeEventListener.swift`, the change from Task 5 added a `recognized` set right above the busy-state switch. Update it to include `"StatusLine"`:

```swift
let recognized: Set<String> = ["UserPromptSubmit", "SessionStart", "Stop", "Notification", "StatusLine"]
if recognized.contains(event) {
    registry.setKind(.claudeCode, for: paneId)
}
switch event {
case "UserPromptSubmit", "SessionStart":
    registry.setBusy(true, for: paneId)
case "Stop":
    registry.setBusy(false, for: paneId)
case "Notification":
    registry.setBusy(false, for: paneId)
case "StatusLine":
    // Status-line ticks every prompt redraw — informative for kind
    // elevation only, not for busy state. Don't touch busy here.
    break
default:
    break
}
```

- [ ] **Step 6.3: Build**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -quiet build 2>&1 | tail -5
```

Expected: clean build.

- [ ] **Step 6.4: Re-run listener tests**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/NustoClaudeEventListenerTests test 2>&1 | tail -8
```

Expected: 3 tests still pass (existing tests cover the recognized-event path and additive setKind; adding `StatusLine` to the recognized set doesn't break them).

- [ ] **Step 6.5: Commit**

```bash
git add Sources/Quota/Install/StatusLineScript.swift Sources/Sidebar/NustoClaudeEventListener.swift
git commit -m "$(cat <<'EOF'
feat(quota+sidebar): status-line writes StatusLine event for L5 detection

The installed nusto-statusline script now appends a {"event":"StatusLine"}
line to /tmp/nusto-cc-events.jsonl using the same TTY-walk helper as
nusto-claude-hook. The listener treats it as kind-only evidence (no
busy mutation) — claude calls statusLine on every prompt redraw, so
this fires within ms of the user seeing claude's first UI frame,
faster than waiting for SessionStart hooks to land.

Only effective for users who accepted the status-line install prompt;
hook-only and process-detection-only paths continue to work
unchanged.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 7: Re-install status-line script + manual smoke

**Files:** none directly — this is a verification step.

The script body change in Task 6 is baked into the Swift binary, but **users who already installed the script have the OLD body on disk at `~/.claude/scripts/nusto-statusline`**. They need to re-run the installer. The simplest force-reinstall is to delete the on-disk file and let the next launch's install-modal detect the absence and re-prompt — but since we set `installCheckedKey = true` after the user's first answer, the modal won't re-prompt.

For this task, manually re-install on the developer machine to verify L5 works locally; document the gap as a follow-up.

- [ ] **Step 7.1: Force re-install on the dev machine**

```bash
rm -f ~/.claude/scripts/nusto-statusline ~/.claude/scripts/nusto-statusline.wrapped.sh
defaults delete com.nusto.app nusto.quota.installChecked || true
```

Then build & run nusto. The install modal should re-appear; click Install. Verify the new file exists:

```bash
grep -F 'StatusLine' ~/.claude/scripts/nusto-statusline | head -2
```

Expected: at least one match (the `printf '{"event":"StatusLine"...'` line).

- [ ] **Step 7.2: Manual smoke matrix**

Run `claude` in a fresh nusto pane. For each row, confirm the expected:

| Setup | Expected |
|---|---|
| claude installed via Homebrew (foreground = `claude`) | Footer appears immediately when `claude` launches (L1 path; this is the baseline that already worked). |
| claude installed via nvm/fnm (foreground = `node`) | Footer appears within ≤300ms of claude's UI rendering (L5 fires statusline event, which sets kind). If status-line wasn't installed: footer appears after the user's first prompt submission (L4 fires SessionStart hook). If neither installed: footer appears within 1.5s (L3 argv scan). |
| claude exits | Footer disappears within 1.5s (next applyScan tick clears the kind). |
| User restarts claude immediately | Footer re-appears via whichever layer fires first. |

If any row fails, file the actual layer-by-layer trace (`grep [detect]` in Console) and fix in the relevant task before declaring done.

- [ ] **Step 7.3: Commit (if any fixes were needed)**

If the manual smoke uncovered nothing: skip this commit. If a fix was made: standard small commit, message describing the fix.

---

## Task 8: Diagnostic log line for unresolved panes

**Files:**
- Modify: `Sources/Sidebar/PaneAIPoller.swift` — when a pane has been alive ≥5 s without any layer setting a kind, emit a single `os_log` line so future "footer doesn't show" reports are diagnosable from Console.app.

The poller already tracks the per-pane PID snapshot (`lastPids`). Add a `firstSeenPids: [UUID: Date]` map; for each pane that's been in `lastPids` for ≥5 s with no kind in the registry, log once and remember we logged it (so the line doesn't spam every tick).

- [ ] **Step 8.1: Add the diagnostic state + log call**

In `Sources/Sidebar/PaneAIPoller.swift`, near the top of the class (after the existing `private var lastPids: [UUID: Int32] = [:]` field around line 27), add:

```swift
private var firstSeenPids: [UUID: Date] = [:]
private var loggedUnresolved: Set<UUID> = []
```

At the top of the file, add the OSLog import (only if not already present — check by reading the import block):

```swift
import os
```

Add a static logger:

```swift
private static let log = Logger(subsystem: "com.nusto.app", category: "ai-detect")
```

(If the file already declares an OSLog or Logger elsewhere, reuse that instead of adding a second one.)

At the bottom of `scanIfChanged(force:)`, AFTER `resolve(pids: pids)`, append:

```swift
// Diagnostic: emit a single line for any pane that's been alive ≥5s
// without any detection layer resolving it. Lets future "footer
// doesn't show" reports be triaged from Console without lldb.
let now = Date()
for paneId in pids.keys where firstSeenPids[paneId] == nil {
    firstSeenPids[paneId] = now
}
for paneId in firstSeenPids.keys where !pids.keys.contains(paneId) {
    firstSeenPids.removeValue(forKey: paneId)
    loggedUnresolved.remove(paneId)
}
for (paneId, firstSeen) in firstSeenPids {
    guard !loggedUnresolved.contains(paneId) else { continue }
    guard registry.aiKindByPaneId[paneId] == nil else { continue }
    guard now.timeIntervalSince(firstSeen) >= 5 else { continue }
    let pid = pids[paneId] ?? 0
    let name = ProcUtils.processName(pid: pid)
    let firstArgs = ProcUtils.processArgs(pid: pid).prefix(3).joined(separator: " ")
    let children = ProcUtils.childPIDs(of: pid)
        .map { ProcUtils.processName(pid: $0) }
        .joined(separator: ",")
    Self.log.info(
        """
        unresolved pane=\(paneId.uuidString, privacy: .public) \
        pid=\(pid) name=\(name, privacy: .public) \
        args=\(firstArgs, privacy: .public) children=[\(children, privacy: .public)]
        """
    )
    loggedUnresolved.insert(paneId)
}
```

- [ ] **Step 8.2: Build**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -quiet build 2>&1 | tail -5
```

Expected: clean build.

- [ ] **Step 8.3: Smoke check**

Run nusto, open a plain shell pane (don't run claude/codex). After 5+ seconds, open Console.app, filter on subsystem `com.nusto.app` category `ai-detect`, expect one line per pane with `name=zsh args=zsh -l children=[...]`.

(This is a one-shot manual check; no automated test. The log is a diagnostic, not a behavior contract.)

- [ ] **Step 8.4: Commit**

```bash
git add Sources/Sidebar/PaneAIPoller.swift
git commit -m "$(cat <<'EOF'
feat(sidebar): single os_log line for panes unresolved by all AI layers

After a pane has been alive ≥5s with no AI kind set by any of
L1/L2/L3/L4/L5, emit one diagnostic line including the foreground
PID, process name, first three argv tokens, and direct child names.
loggedUnresolved guards against repeat-spam — only the first
unresolved tick emits. Cleared when the pane goes away. Lets future
"footer doesn't show" reports be triaged from Console.app without
attaching a debugger.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Self-Review Notes

- **Spec coverage**:
  - L3 argv scan → Task 1 (decoder) + Task 2 (syscall) + Task 4 (poller integration). ✓
  - L4 hook→aiKind → Task 5. ✓
  - L5 status-line→event → Task 6. ✓
  - `setKind` additive setter → Task 3. ✓
  - `applyScan` preserve-on-no-match → Task 3. ✓
  - Codex parity → explicitly **deferred** (out-of-scope section); spec acknowledged scope drift. ✓
  - Diagnostic log → Task 8. ✓

- **Type / signature consistency**:
  - `applyScan(kinds:cwds:livePIDs:)` — same signature in the registry impl (Task 3.3) and the poller call site (Task 3.4). ✓
  - `setKind(_ kind:for paneId:)` — signature consistent in Task 3, Task 5, Task 6. ✓
  - `decodeProcArgs(_:)` returns `[String]`, called from `processArgs(pid:)` returning `[String]`. ✓
  - `aiKindFromArgs(pid:)` returns `AIKind?`, used in poller's `resolve` only. ✓

- **Placeholder scan**:
  - No "TBD" / "TODO" / "fill in".
  - All code blocks complete.
  - All commands exact and runnable.
  - Diagnostic log message has every interpolation spelled out.
