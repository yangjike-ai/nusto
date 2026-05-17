# Remote Shell Sessions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Relax `RemoteSessionRegistry` so every `.terminal` pane (not just Claude/Codex AI sessions) is broadcast to remote-web, with non-AI panes appearing as `kind = "shell"`. No protocol changes; `nusto-remote/src/shared/protocol.ts:16` already declares the `shell` case.

**Architecture:** Introduce a value type `RemoteSessionSource` that wraps either `RemoteAIProcessKind` (the existing AI tag) or `.shell`. The detection path stays — `RemoteProcessTree.detectAI(...)` keeps returning `RemoteAIProcessKind?` — but the registry now treats a `nil` AI detection as `.shell` instead of "skip". `RemoteController.publishOnce` filters by source kind so the Quota Bar's `aiSessionCount` doesn't inflate.

**Tech Stack:** Swift 5.10, SwiftUI, XCTest. macOS 13+. `xcodebuild -project nusto.xcodeproj -scheme Nusto`.

**Spec:** `docs/superpowers/specs/2026-05-17-remote-shell-and-tabs-design.md` (commit `feac329`), section F1.

---

## File Plan

**Touched (Sources):**
- `Sources/Remote/RemoteProcessTree.swift` — add `RemoteSessionSource` enum + helpers next to existing `RemoteAIProcessKind`.
- `Sources/Remote/RemoteSessionRegistry.swift` — rename `currentAISessions()` → `currentSessions()`; drop the `guard let kind = detectAI(...) else { return nil }`; classify each handle into a `RemoteSessionSource`; drop the same guard in `handle(forSessionId:)`.
- `Sources/Remote/RemoteController.swift` — call site rename at line 304; change `snapshot.aiSessionCount = sessions.count` to filter out `.shell`.

**Touched (Tests):**
- `Tests/RemoteTests/RemoteSessionRegistryTests.swift` — rename / rewrite existing 4 cases; add 2 new shell-pane cases.

**Touched (Docs):**
- `docs/smoke-test.md` — add a one-liner manual smoke for "shell pane appears in remote-web".

**No new files. No deletions.**

---

## Pre-flight

- [ ] **Step 0.1: Verify clean tree on master**

```bash
git status
git log --oneline -3
```

Expected: working tree clean; HEAD includes `feac329 docs(spec): remote shell sessions + workspace tabs design` or is a descendant.

- [ ] **Step 0.2: Baseline build + tests pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test 2>&1 | tail -30
```

Expected: `** TEST SUCCEEDED **`. If anything is red, stop — pre-existing failures must be fixed before this plan.

- [ ] **Step 0.3: Commit prefix convention**

All commits in this plan use the prefix `feat(remote):` or `refactor(remote):` or `test(remote):` / `docs(remote):` as appropriate. The spec in `docs/superpowers/specs/2026-05-17-remote-shell-and-tabs-design.md` is the source of truth for design questions — do not re-litigate.

---

## Task 1: `RemoteSessionSource` enum

**Files:**
- Modify: `Sources/Remote/RemoteProcessTree.swift` (add enum + tests use it via `@testable import Nusto`)
- Modify: `Tests/RemoteTests/RemoteSessionRegistryTests.swift` (add a new test file section at the top for the enum, or a sibling file — single test file keeps the diff focused; choose the inline route).

- [ ] **Step 1.1: Write the failing test for `RemoteSessionSource` mappings**

In `Tests/RemoteTests/RemoteSessionRegistryTests.swift`, append a new test method at the bottom of the class:

```swift
    @MainActor
    func testRemoteSessionSource_aiMapsToKindAndTitle() {
        let claude = RemoteSessionSource.ai(.claude)
        XCTAssertEqual(claude.sessionKind, .claudeCode)
        XCTAssertEqual(claude.defaultTitle, "Claude")
        XCTAssertTrue(claude.isAI)

        let codex = RemoteSessionSource.ai(.codex)
        XCTAssertEqual(codex.sessionKind, .codex)
        XCTAssertEqual(codex.defaultTitle, "Codex")
        XCTAssertTrue(codex.isAI)
    }

    @MainActor
    func testRemoteSessionSource_shellMapsToShellKindAndDefaultTitle() {
        let shell = RemoteSessionSource.shell
        XCTAssertEqual(shell.sessionKind, .shell)
        XCTAssertEqual(shell.defaultTitle, "shell")
        XCTAssertFalse(shell.isAI)
    }
```

- [ ] **Step 1.2: Run tests to verify they fail (type undefined)**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test \
  -only-testing:NustoTests/RemoteSessionRegistryTests/testRemoteSessionSource_aiMapsToKindAndTitle 2>&1 | tail -20
```

Expected: compile error `cannot find 'RemoteSessionSource' in scope`.

- [ ] **Step 1.3: Add the enum to `RemoteProcessTree.swift`**

In `Sources/Remote/RemoteProcessTree.swift`, immediately AFTER the existing `RemoteAIProcessKind` enum (which ends at line 27), add:

```swift
enum RemoteSessionSource: Equatable {
    case ai(RemoteAIProcessKind)
    case shell

    var sessionKind: RemoteSessionKind {
        switch self {
        case .ai(let kind): kind.sessionKind
        case .shell: .shell
        }
    }

    var defaultTitle: String {
        switch self {
        case .ai(let kind): kind.title
        case .shell: "shell"
        }
    }

    var isAI: Bool {
        if case .ai = self { return true }
        return false
    }
}
```

- [ ] **Step 1.4: Run tests to verify they pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test \
  -only-testing:NustoTests/RemoteSessionRegistryTests/testRemoteSessionSource_aiMapsToKindAndTitle \
  -only-testing:NustoTests/RemoteSessionRegistryTests/testRemoteSessionSource_shellMapsToShellKindAndDefaultTitle 2>&1 | tail -10
```

Expected: both tests pass.

- [ ] **Step 1.5: Commit**

```bash
git add Sources/Remote/RemoteProcessTree.swift Tests/RemoteTests/RemoteSessionRegistryTests.swift
git commit -m "feat(remote): add RemoteSessionSource enum for AI/shell classification

Wraps RemoteAIProcessKind so the registry can carry a 'this pane is a
plain shell' tag alongside the existing AI cases, without inflating
RemoteAIProcessKind itself (which is what detectAI returns)."
```

---

## Task 2: `RemoteSessionRegistry` — broadcast all terminal panes

**Files:**
- Modify: `Sources/Remote/RemoteSessionRegistry.swift` (lines 31–61: `currentAISessions`, `handle(forSessionId:)`)
- Modify: `Tests/RemoteTests/RemoteSessionRegistryTests.swift` (existing 4 cases adjust + 2 new)

- [ ] **Step 2.1: Rewrite the first existing test to expect both panes in the broadcast**

In `Tests/RemoteTests/RemoteSessionRegistryTests.swift`, replace the entire `testBuildSessions_includesOnlyAIPanes` method (lines 5–38) with this renamed + widened version:

```swift
    @MainActor
    func testBuildSessions_includesAllTerminalPanes() {
        let registry = RemoteSessionRegistry(
            processSnapshot: {
                [
                    ProcInfo(pid: 10, ppid: 1, name: "zsh"),
                    ProcInfo(pid: 11, ppid: 10, name: "claude"),
                    ProcInfo(pid: 20, ppid: 1, name: "zsh")
                ]
            },
            now: { Date(timeIntervalSince1970: 1_777_831_200) }
        )
        let aiPane = UUID(uuidString: "00000000-0000-0000-0000-000000000011")!
        let shellPane = UUID(uuidString: "00000000-0000-0000-0000-000000000022")!

        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: aiPane,
            title: "Claude",
            foregroundPID: 10,
            visibleText: "claude screen"
        ))
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: shellPane,
            title: "Shell",
            foregroundPID: 20,
            visibleText: "shell screen"
        ))

        let sessions = registry.currentSessions()

        XCTAssertEqual(sessions.map(\.sessionId), [
            "pane_00000000-0000-0000-0000-000000000011",
            "pane_00000000-0000-0000-0000-000000000022"
        ])
        XCTAssertEqual(sessions.map(\.kind), [.claudeCode, .shell])
        XCTAssertEqual(sessions[0].capabilities, [.text, .enter, .escape])
        XCTAssertEqual(sessions[1].capabilities, [.text, .enter, .escape])
    }
```

- [ ] **Step 2.2: Rewrite the second + third existing tests (cwd + workspace name) to also call the new method**

In the same file, change every remaining `registry.currentAISessions()` call to `registry.currentSessions()`. Three more occurrences:

- `testBuildSessions_carriesWorkspaceAndAbbreviatesCwd` line 63: `let session = registry.currentSessions().first`
- `testBuildSessions_leavesCwdNilWhenUnknown` line 90: `let session = registry.currentSessions().first`

(There are no other behavioural changes for these two cases — they already test an AI pane, which still works after the rename.)

- [ ] **Step 2.3: Rewrite `testHandleForSession_returnsNilWhenPaneStopsBeingAI` for shell-allowed semantics**

In the same file, replace the entire `testHandleForSession_returnsNilWhenPaneStopsBeingAI` method (lines 95–115) with:

```swift
    @MainActor
    func testHandleForSession_returnsHandleEvenWhenPaneIsPlainShell() {
        var snapshot = [
            ProcInfo(pid: 10, ppid: 1, name: "zsh"),
            ProcInfo(pid: 11, ppid: 10, name: "claude")
        ]
        let registry = RemoteSessionRegistry(processSnapshot: { snapshot })
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000033")!
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 10,
            visibleText: ""
        )

        registry.upsertTerminal(handle)
        let sessionId = "pane_\(paneId.uuidString.lowercased())"
        XCTAssertNotNil(registry.handle(forSessionId: sessionId))

        // Pane transitions from Claude → plain shell. After the relaxation,
        // the handle still resolves so remote-web can keep showing it as a
        // kind=shell session.
        snapshot = [ProcInfo(pid: 10, ppid: 1, name: "zsh")]
        XCTAssertNotNil(registry.handle(forSessionId: sessionId))
    }

    @MainActor
    func testHandleForSession_returnsNilWhenPaneIsUnknown() {
        let registry = RemoteSessionRegistry(processSnapshot: { [] })
        XCTAssertNil(registry.handle(forSessionId: "pane_unknown"))
        XCTAssertNil(registry.handle(forSessionId: "not_a_session"))
    }
```

- [ ] **Step 2.4: Run all `RemoteSessionRegistryTests` to verify they fail with the expected reasons**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test \
  -only-testing:NustoTests/RemoteSessionRegistryTests 2>&1 | tail -40
```

Expected: compile errors `value of type 'RemoteSessionRegistry' has no member 'currentSessions'` plus assertion failures in `testBuildSessions_includesAllTerminalPanes` (only the AI pane is returned today).

- [ ] **Step 2.5: Replace `currentAISessions()` with `currentSessions()` in `RemoteSessionRegistry.swift`**

Replace lines 31–51 in `Sources/Remote/RemoteSessionRegistry.swift` with:

```swift
    func currentSessions() -> [RemoteSessionDescriptor] {
        let processes = processSnapshot()
        return terminals.values
            .map { handle -> RemoteSessionDescriptor in
                let source: RemoteSessionSource
                if let aiKind = RemoteProcessTree.detectAI(
                    foregroundPID: handle.foregroundPID(),
                    processes: processes
                ) {
                    source = .ai(aiKind)
                } else {
                    source = .shell
                }
                let resolvedTitle = handle.title.isEmpty ? source.defaultTitle : handle.title
                return RemoteSessionDescriptor(
                    sessionId: Self.sessionId(for: handle.paneId),
                    title: resolvedTitle,
                    kind: source.sessionKind,
                    status: .waiting,
                    lastActiveAt: Self.iso8601(now()),
                    capabilities: [.text, .enter, .escape],
                    workspaceName: handle.workspaceName,
                    cwd: handle.cwd().map(Self.abbreviateHomeDirectory)
                )
            }
            .sorted { $0.sessionId < $1.sessionId }
    }
```

- [ ] **Step 2.6: Drop the AI guard in `handle(forSessionId:)`**

Replace lines 53–61 in `Sources/Remote/RemoteSessionRegistry.swift` with:

```swift
    func handle(forSessionId sessionId: String) -> RemoteTerminalHandle? {
        guard let paneId = Self.paneId(fromSessionId: sessionId) else { return nil }
        return terminals[paneId]
    }
```

(The `processSnapshot()` call and the `detectAI` check are both gone; shells now resolve too.)

- [ ] **Step 2.7: Run all `RemoteSessionRegistryTests` to verify pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test \
  -only-testing:NustoTests/RemoteSessionRegistryTests 2>&1 | tail -20
```

Expected: all 7 tests in `RemoteSessionRegistryTests` pass.

- [ ] **Step 2.8: Commit**

```bash
git add Sources/Remote/RemoteSessionRegistry.swift Tests/RemoteTests/RemoteSessionRegistryTests.swift
git commit -m "feat(remote): broadcast all terminal panes, not just AI sessions

Rename RemoteSessionRegistry.currentAISessions() → currentSessions().
Drop the AI-only filter and the detectAI gate in handle(forSessionId:).
Non-AI panes now appear with kind=shell + title from Pane.title (or
'shell' default). nusto-remote protocol already supports this kind."
```

---

## Task 3: `RemoteController` — rename call + `aiSessionCount` filter

**Files:**
- Modify: `Sources/Remote/RemoteController.swift` (line 304-305).

There is no controller-level test for `aiSessionCount` that the build cares about (existing controller tests don't assert on it); we rely on the registry tests + the manual smoke. So no test changes here.

- [ ] **Step 3.1: Replace lines 304–305 in `RemoteController.swift`**

Find:

```swift
        let sessions = sessionRegistry.currentAISessions()
        snapshot.aiSessionCount = sessions.count
```

Replace with:

```swift
        let sessions = sessionRegistry.currentSessions()
        snapshot.aiSessionCount = sessions.lazy.filter { $0.kind != .shell }.count
```

(Rationale: `aiSessionCount` drives the Quota Bar's AI session indicator — it must stay a count of AI panes, not all panes. Filtering by `kind != .shell` is the simplest expression and stays correct if future kinds are added.)

- [ ] **Step 3.2: Build + run the full test suite to confirm nothing else broke**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test 2>&1 | tail -30
```

Expected: `** TEST SUCCEEDED **`. If a different `RemoteControllerTests` case fails because of the broadcast widening (it shouldn't — `RemoteControllerTests` mocks the registry directly), fix that test to match the new contract.

- [ ] **Step 3.3: Commit**

```bash
git add Sources/Remote/RemoteController.swift
git commit -m "refactor(remote): keep aiSessionCount AI-only after broadcast widening

currentSessions() now also returns shell sessions; the Quota Bar input
must filter them out so the 'N AI sessions' label stays accurate."
```

---

## Task 4: Smoke-test doc update

**Files:**
- Modify: `docs/smoke-test.md`

- [ ] **Step 4.1: Locate the remote section in `docs/smoke-test.md`**

```bash
grep -n -i "remote\|pairing" docs/smoke-test.md | head -10
```

Identify the line range that covers the remote-web pairing flow (it follows the Heartbeat section).

- [ ] **Step 4.2: Add a manual step**

After the existing remote pairing steps (just before the next major section), append a numbered item like:

```markdown
N. After pairing, on the Mac open a brand-new pane and leave it as a plain shell
   (do not start `claude` or `codex`). In remote-web's session list, expect that
   pane to appear within ~1 s with kind label "shell" (not hidden, not labelled
   as AI). Switching to it should show the live shell prompt.
```

(Replace `N` with the next numeric step in that section. Match the existing voice — terse imperative.)

- [ ] **Step 4.3: Commit**

```bash
git add docs/smoke-test.md
git commit -m "docs(remote): note shell sessions in the manual smoke checklist"
```

---

## Verification

- [ ] **Step V.1: Full test suite green**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test 2>&1 | tail -10
```

Expected: `** TEST SUCCEEDED **`.

- [ ] **Step V.2: Confirm no leftover `currentAISessions` references**

```bash
grep -rn "currentAISessions" Sources Tests 2>/dev/null
```

Expected: no output.

- [ ] **Step V.3: Manual smoke (per `docs/smoke-test.md` new step)**

1. Build + launch nusto locally.
2. Pair remote-web.
3. Open a fresh pane, leave it as zsh.
4. In remote-web, confirm the pane shows up with `kind = shell`.
5. Open Claude in another pane; confirm it shows up with `kind = claude-code` and that the Quota Bar's "N AI sessions" count is `1` (not `2`).

- [ ] **Step V.4: Log final commit hash for traceability**

```bash
git log --oneline -5
```

Plan complete when V.1–V.4 all pass.
