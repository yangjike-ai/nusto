# Terminal Scrollback History Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the Web Remote (`nusto-remote`) display up to 500 lines of terminal scrollback so users can scroll up to see history, instead of being stuck on the current viewport.

**Architecture:** Reuse the existing per-second `screen.replace` snapshot path. Mac side switches the Ghostty selection from `GHOSTTY_POINT_VIEWPORT` to `GHOSTTY_POINT_SCREEN`, post-trims to last 500 lines, and bumps the payload size cap to 512KB. Web side configures xterm.js with `scrollback: 500`, fixes the `overflow: hidden` CSS that blocks scrolling, and keeps the existing `reset()+clear()+write()` feed pattern (the larger payload now naturally populates xterm's scrollback). No new protocol message types — same `RemoteSessionScreenReplace` carries more data.

**Tech Stack:** Swift / Ghostty C API (Mac), TypeScript / React / xterm.js 6.0 / Zod (Web), WebSocket JSON protocol.

---

## Decision Record

| Decision | Value | Source |
|---|---|---|
| Scrollback line cap | 500 lines | user 2026-05-07 |
| Initial sync strategy | Full snapshot (every second, not lazy) | user 2026-05-07 |
| Per-message size limit | 256KB → **512KB** | user 2026-05-07 |
| Protocol approach | Reuse `screen.replace`, don't add new message | author 2026-05-07 |

---

## File Map

**Mac (`/Users/quying/work/gitlab/nusto/`):**
- Modify `Sources/Terminal/TerminalSurface.swift` — add `readScreenText(maxLines:)` reading `GHOSTTY_POINT_SCREEN`
- Modify `Sources/Terminal/GhosttyTerminalView.swift` — add `remoteScreenSnapshot()` wrapper
- Modify `Sources/Remote/RemoteSessionRegistry.swift` — extend `RemoteTerminalHandle` with `screenText` closure
- Modify `Sources/Remote/RemoteScreenSnapshotter.swift` — bump `screenReplaceDataLimit` to 524_288, route screen-replace path to `screenText`
- Add `nustoTests/RemoteScreenSnapshotterTests.swift` test cases (or extend existing)

**Web (`/Users/quying/work/gitlab/nusto-remote/`):**
- Modify `src/shared/protocol.ts` — bump `SessionScreenReplaceSchema.data` max to `512 * 1024`
- Modify `src/web/components/TerminalViewport.tsx` — add `scrollback: 500` xterm option, ensure feed populates scrollback correctly
- Modify `src/web/styles.css` — change `.terminal-viewport { overflow: hidden }` and tune chain so xterm's internal scroll works on iOS

---

## Task 0: Spike — Validate Ghostty `GHOSTTY_POINT_SCREEN` behavior

**Why:** The whole plan rests on the assumption that `GHOSTTY_POINT_SCREEN` returns scrollback + active screen as a single text blob. The Ghostty headers don't document this precisely. Spike before committing.

**Files:**
- Modify temporarily: `/Users/quying/work/gitlab/nusto/Sources/Terminal/TerminalSurface.swift`

- [ ] **Step 1:** Add a temporary debug method `debugDumpScreenText()` that swaps the two `GHOSTTY_POINT_VIEWPORT` literals on lines 205 and 211 of `TerminalSurface.swift` for `GHOSTTY_POINT_SCREEN`, calls `ghostty_surface_read_text`, and `print()`s the result with line count and byte length.

```swift
func debugDumpScreenText() {
    guard let h = handle else { print("[spike] no handle"); return }
    let selection = ghostty_selection_s(
        top_left: ghostty_point_s(tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
        bottom_right: ghostty_point_s(tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
        rectangle: false
    )
    var out = ghostty_text_s()
    guard ghostty_surface_read_text(h, selection, &out) else { print("[spike] read failed"); return }
    defer { ghostty_surface_free_text(h, &out) }
    let bytes = Int(out.text_len)
    let text = out.text.flatMap { String(data: Data(bytes: $0, count: bytes), encoding: .utf8) } ?? ""
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
    print("[spike] SCREEN bytes=\(bytes) lines=\(lines)")
    print("[spike] first 200 chars: \(String(text.prefix(200)))")
    print("[spike] last 200 chars: \(String(text.suffix(200)))")
}
```

- [ ] **Step 2:** Wire a debug menu item or temporary keystroke that invokes `debugDumpScreenText()` on the active surface. (Choose whichever is fastest in the existing app.)

- [ ] **Step 3:** Run the app, open a terminal, run `seq 1 1000` to generate scrollback, then trigger the dump. **Acceptance:**
  - Output contains `1` near the top and `1000` near the bottom (or last viewport line)
  - Reported `lines` is roughly `min(scrollback_lines + viewport_rows, ghostty_max_buffer)`
  - If `lines < 100`: SCREEN is *not* what we want — also try `GHOSTTY_POINT_SURFACE` and use whichever returns scrollback.

- [ ] **Step 4:** Record findings in this plan as a **Spike Result** comment block at the top of Task 1, including which tag (`SCREEN` or `SURFACE`) returns scrollback, byte size for 1000 lines, and any UTF-8 / CJK quirks observed.

- [ ] **Step 5:** Revert all spike code (do NOT commit). The spike is investigation-only.

---

## Task 1: Spike — Validate iOS Safari nested scroll on real device

**Why:** The current container chain is `.phone-screen(hidden) > .terminal-surface(auto) > .terminal-viewport(hidden) > .xterm`. iOS Safari has known issues with nested `overflow:auto`. Confirm xterm's internal scroll works on iPhone before designing the CSS fix.

**Files:**
- Modify temporarily: `/Users/quying/work/gitlab/nusto-remote/src/web/components/TerminalViewport.tsx`
- Modify temporarily: `/Users/quying/work/gitlab/nusto-remote/src/web/styles.css`

- [ ] **Step 1:** In `TerminalViewport.tsx`, add `scrollback: 500` to the `new Terminal({...})` options block (after line 23 `rows`).

- [ ] **Step 2:** In `styles.css` line 204, change `overflow: hidden;` to `overflow: auto;` on `.terminal-viewport`.

- [ ] **Step 3:** Run dev server (`npm run dev` or whatever is configured), connect from a real iPhone Safari, open a terminal session that has run something with >100 lines of output (e.g., `seq 1 200`).

- [ ] **Step 4:** Acceptance test on real iPhone:
  - Two-finger swipe / one-finger drag should scroll the terminal up to show earlier lines
  - Scrolling does not bubble out and bounce the page
  - xterm's own scrollbar appears (or scroll behavior works without visible bar)

- [ ] **Step 5:** Record findings in this plan as a **Spike Result** comment under Task 6 (CSS task), noting whether the simple `overflow:auto` change is sufficient or whether `.phone-screen` and `.terminal-surface` also need adjustment.

- [ ] **Step 6:** Revert spike changes (do NOT commit).

---

## Task 2: Bump Web protocol size limit

**Files:**
- Modify: `/Users/quying/work/gitlab/nusto-remote/src/shared/protocol.ts:93`

- [ ] **Step 1:** Find existing zod test, if any.

```bash
cd /Users/quying/work/gitlab/nusto-remote
grep -rn "SessionScreenReplaceSchema" src/
```

- [ ] **Step 2:** Write a failing test in `src/shared/protocol.test.ts` (create file if missing).

```typescript
import { describe, it, expect } from "vitest";
import { SessionScreenReplaceSchema } from "./protocol";

describe("SessionScreenReplaceSchema", () => {
  it("accepts payloads up to 512 KB", () => {
    const data = "x".repeat(512 * 1024);
    const result = SessionScreenReplaceSchema.safeParse({
      session_id: "pane_test",
      seq: 1,
      format: "plain",
      data
    });
    expect(result.success).toBe(true);
  });

  it("rejects payloads over 512 KB", () => {
    const data = "x".repeat(512 * 1024 + 1);
    const result = SessionScreenReplaceSchema.safeParse({
      session_id: "pane_test",
      seq: 1,
      format: "plain",
      data
    });
    expect(result.success).toBe(false);
  });
});
```

- [ ] **Step 3:** Run test, confirm the 512KB acceptance case **fails** (current limit is 256KB).

```bash
npm test -- protocol.test
```

- [ ] **Step 4:** Change `protocol.ts:93` from `data: z.string().max(256 * 1024)` to `data: z.string().max(512 * 1024)`.

- [ ] **Step 5:** Run test again, both cases should pass.

- [ ] **Step 6:** Commit.

```bash
cd /Users/quying/work/gitlab/nusto-remote
git add src/shared/protocol.ts src/shared/protocol.test.ts
git commit -m "feat(protocol): raise screen-replace data cap to 512KB for scrollback"
```

---

## Task 3: Mac side — add `readScreenText(maxLines:)` to `TerminalSurface`

**Files:**
- Modify: `/Users/quying/work/gitlab/nusto/Sources/Terminal/TerminalSurface.swift:191-218`

> **Spike Result for Task 0:** _(fill in: which tag — `GHOSTTY_POINT_SCREEN` or `GHOSTTY_POINT_SURFACE` — returned full scrollback. Use that tag below.)_

- [ ] **Step 1:** Add the new method below `readVisibleText()` (after line 200):

```swift
func readScreenText(maxLines: Int) -> String {
    guard let h = handle else { return "" }
    let selection = ghostty_selection_s(
        top_left: ghostty_point_s(
            tag: GHOSTTY_POINT_SCREEN,  // <-- replace with SURFACE if spike showed that one returns scrollback
            coord: GHOSTTY_POINT_COORD_TOP_LEFT,
            x: 0, y: 0
        ),
        bottom_right: ghostty_point_s(
            tag: GHOSTTY_POINT_SCREEN,
            coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT,
            x: 0, y: 0
        ),
        rectangle: false
    )
    var out = ghostty_text_s()
    guard ghostty_surface_read_text(h, selection, &out) else { return "" }
    defer { ghostty_surface_free_text(h, &out) }
    guard let cstr = out.text, out.text_len > 0 else { return "" }
    let data = Data(bytes: cstr, count: Int(out.text_len))
    let full = String(data: data, encoding: .utf8) ?? ""
    return Self.tailLines(full, maxLines: maxLines)
}

static func tailLines(_ text: String, maxLines: Int) -> String {
    guard maxLines > 0 else { return "" }
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    if lines.count <= maxLines { return text }
    return lines.suffix(maxLines).joined(separator: "\n")
}
```

- [ ] **Step 2:** In a unit test file (create `nustoTests/TerminalSurfaceTests.swift` if missing), test `tailLines` directly — it's a pure function, easy to test without Ghostty handle.

```swift
import XCTest
@testable import nusto

final class TerminalSurfaceTailLinesTests: XCTestCase {
    func testReturnsAllWhenUnderLimit() {
        let input = "a\nb\nc"
        XCTAssertEqual(TerminalSurface.tailLines(input, maxLines: 10), "a\nb\nc")
    }

    func testReturnsLastNWhenOverLimit() {
        let input = (1...10).map(String.init).joined(separator: "\n")
        XCTAssertEqual(TerminalSurface.tailLines(input, maxLines: 3), "8\n9\n10")
    }

    func testHandlesEmpty() {
        XCTAssertEqual(TerminalSurface.tailLines("", maxLines: 5), "")
    }

    func testZeroMaxLinesReturnsEmpty() {
        XCTAssertEqual(TerminalSurface.tailLines("a\nb", maxLines: 0), "")
    }
}
```

- [ ] **Step 3:** Run tests. The `tailLines` tests should pass; the `readScreenText` integration is verified manually in Task 7.

```bash
cd /Users/quying/work/gitlab/nusto
xcodebuild test -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/TerminalSurfaceTailLinesTests
```

- [ ] **Step 4:** Commit.

```bash
git add Sources/Terminal/TerminalSurface.swift nustoTests/TerminalSurfaceTests.swift
git commit -m "feat(terminal): add readScreenText for scrollback capture"
```

---

## Task 4: Mac side — expose `screenText` through `RemoteTerminalHandle`

**Files:**
- Modify: `/Users/quying/work/gitlab/nusto/Sources/Terminal/GhosttyTerminalView.swift`
- Modify: `/Users/quying/work/gitlab/nusto/Sources/Remote/RemoteSessionRegistry.swift:75-93`

- [ ] **Step 1:** In `GhosttyTerminalView.swift`, find `remoteVisibleTextSnapshot()` and add a sibling method below it:

```swift
func remoteScreenSnapshot(maxLines: Int) -> String {
    surface?.readScreenText(maxLines: maxLines) ?? ""
}
```

- [ ] **Step 2:** In `RemoteSessionRegistry.swift`, modify `RemoteTerminalHandle` struct (line 75) to add `screenText`:

```swift
struct RemoteTerminalHandle {
    let paneId: UUID
    let title: String
    let foregroundPID: @MainActor () -> Int32?
    let visibleText: @MainActor () -> String
    let screenText: @MainActor (_ maxLines: Int) -> String
    let injectInput: @MainActor (RemoteInput) -> Void
}
```

- [ ] **Step 3:** Update the `live` factory (line 85) to wire it:

```swift
static func live(paneId: UUID, title: String, view: GhosttyTerminalView) -> RemoteTerminalHandle {
    RemoteTerminalHandle(
        paneId: paneId,
        title: title,
        foregroundPID: { [weak view] in view?.remoteForegroundPID() },
        visibleText: { [weak view] in view?.remoteVisibleTextSnapshot() ?? "" },
        screenText: { [weak view] maxLines in view?.remoteScreenSnapshot(maxLines: maxLines) ?? "" },
        injectInput: { [weak view] input in view?.injectRemoteInput(input) }
    )
}
```

- [ ] **Step 4:** Update the `fake` factory (line 96 onward — read it first to see signature). Add a `screenText` parameter defaulting to returning empty or the same as `visibleText`. Update **all call sites of `.fake(...)`** in tests.

```bash
cd /Users/quying/work/gitlab/nusto
grep -rn "RemoteTerminalHandle.fake\|\.fake(paneId" Sources/ nustoTests/
```

For each call site, add a `screenText: { _ in "..." }` argument matching the test's intent.

- [ ] **Step 5:** Build to confirm no compile errors.

```bash
xcodebuild -scheme nusto -destination 'platform=macOS' build
```

- [ ] **Step 6:** Commit.

```bash
git add Sources/
git commit -m "feat(remote): expose screenText handle for scrollback capture"
```

---

## Task 5: Mac side — route screen-replace through `screenText`, raise size cap

**Files:**
- Modify: `/Users/quying/work/gitlab/nusto/Sources/Remote/RemoteScreenSnapshotter.swift:14-85`

- [ ] **Step 1:** Add a constant for the line cap and bump the byte cap.

```swift
static let plainAppendTextLimit = 65_536
static let screenReplaceDataLimit = 524_288   // was 262_144
static let screenReplaceMaxLines = 500
```

- [ ] **Step 2:** Change `makePlainScreenReplaceSnapshot` to call `screenText` instead of `visibleText`:

```swift
private func makePlainScreenReplaceSnapshot(
    sessionId: String,
    handle: RemoteTerminalHandle,
    mode: RemoteScreenPublishMode
) -> RemoteScreenSnapshot? {
    let text = handle.screenText(Self.screenReplaceMaxLines)
    guard !text.isEmpty else { return nil }
    guard text.count <= Self.screenReplaceDataLimit else { return nil }
    let key = StateKey(sessionId: sessionId, mode: mode)
    guard lastTextByKey[key] != text else { return nil }

    lastTextByKey[key] = text
    let nextSeq = nextSequence(for: key)

    return .screenReplace(RemoteSessionScreenReplace(
        sessionId: sessionId,
        seq: nextSeq,
        format: .plain,
        data: text,
        cols: nil,
        rows: nil
    ))
}
```

(Leave `makePlainAppendSnapshot` untouched — it still uses `visibleText` for its "growing log" semantics.)

- [ ] **Step 3:** Add or extend a test in `nustoTests/RemoteScreenSnapshotterTests.swift`:

```swift
func testScreenReplaceUsesScreenTextWith500LineCap() {
    let snapshotter = RemoteScreenSnapshotter()
    var capturedMax: Int?
    let handle = RemoteTerminalHandle.fake(
        paneId: UUID(),
        title: "test",
        foregroundPID: nil,
        visibleText: { "ignored" },
        screenText: { maxLines in
            capturedMax = maxLines
            return "line1\nline2"
        },
        injectInput: { _ in }
    )
    let snap = snapshotter.makeSnapshot(sessionId: "pane_x", handle: handle, mode: .plainScreenReplace)
    XCTAssertEqual(capturedMax, 500)
    if case .screenReplace(let payload) = snap {
        XCTAssertEqual(payload.data, "line1\nline2")
    } else {
        XCTFail("expected screenReplace")
    }
}

func testScreenReplaceRejectsOver512KB() {
    let snapshotter = RemoteScreenSnapshotter()
    let big = String(repeating: "x", count: 524_289)
    let handle = RemoteTerminalHandle.fake(
        paneId: UUID(), title: "t",
        foregroundPID: nil, visibleText: { "" },
        screenText: { _ in big },
        injectInput: { _ in }
    )
    XCTAssertNil(snapshotter.makeSnapshot(sessionId: "pane_x", handle: handle, mode: .plainScreenReplace))
}
```

- [ ] **Step 4:** Run tests, confirm both pass.

```bash
xcodebuild test -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/RemoteScreenSnapshotterTests
```

- [ ] **Step 5:** Commit.

```bash
git add Sources/Remote/RemoteScreenSnapshotter.swift nustoTests/RemoteScreenSnapshotterTests.swift
git commit -m "feat(remote): screen-replace now sends 500-line scrollback (cap 512KB)"
```

---

## Task 6: Web side — fix CSS overflow chain

> **Spike Result for Task 1:** _(fill in: was `overflow:auto` on `.terminal-viewport` alone enough? Or did `.phone-screen` / `.terminal-surface` also need changes for iOS scroll?)_

**Files:**
- Modify: `/Users/quying/work/gitlab/nusto-remote/src/web/styles.css:200-205`

- [ ] **Step 1:** Change `.terminal-viewport` overflow to allow xterm's own scroll to bubble up. Default plan (revise per spike result):

```css
.terminal-viewport {
  width: max-content;
  min-width: 100%;
  min-height: calc(100% - 24px);
  overflow: visible;       /* was: hidden — let xterm's internal viewport scroll */
}
```

- [ ] **Step 2:** Apply any additional changes Task 1's spike identified (e.g., `-webkit-overflow-scrolling: touch` on `.xterm-viewport`, or `overscroll-behavior: contain` on `.terminal-surface`).

- [ ] **Step 3:** Manual verify in desktop browser: open a session with scrollback, mouse-wheel up/down works.

- [ ] **Step 4:** Manual verify on iPhone: touch-drag scrolls.

- [ ] **Step 5:** Commit.

```bash
cd /Users/quying/work/gitlab/nusto-remote
git add src/web/styles.css
git commit -m "fix(web): allow xterm scrollback to scroll on touch"
```

---

## Task 7: Web side — configure xterm scrollback

**Files:**
- Modify: `/Users/quying/work/gitlab/nusto-remote/src/web/components/TerminalViewport.tsx:17-48`

- [ ] **Step 1:** Add `scrollback: 500` to the `new Terminal({...})` options. Insert after line 23 (`rows`):

```typescript
const terminal = new Terminal({
  allowProposedApi: false,
  convertEol: true,
  cursorBlink: false,
  disableStdin: true,
  cols: props.screen.cols ?? 96,
  rows: props.screen.rows ?? 32,
  scrollback: 500,
  fontFamily: 'ui-monospace, ...',
  // ... rest unchanged
});
```

- [ ] **Step 2:** Confirm the existing feed pattern (lines 70-72) still works. Re-read:

```typescript
terminal.reset();
terminal.clear();
terminal.write(renderData(props.screen));
```

`reset()` wipes scrollback. After writing 500 lines, xterm displays the last `rows` lines as viewport and pushes the rest into scrollback automatically. **No change to the feed logic needed**, but confirm by running locally.

- [ ] **Step 3:** Manual verify: in the connected Mac app, run `seq 1 600` in a terminal. After 1 second, the Web view should display the bottom rows AND let you scroll up to see line ~100 (since cap is 500, lines 1-99 are dropped).

- [ ] **Step 4:** Commit.

```bash
git add src/web/components/TerminalViewport.tsx
git commit -m "feat(web): enable 500-line scrollback in xterm"
```

---

## Task 8: Integration — end-to-end on real iPhone

**Files:** none (verification only)

- [ ] **Step 1:** Pull latest on both repos, build & launch nusto Mac app, start dev server for nusto-remote, pair an iPhone.

- [ ] **Step 2:** In the Mac terminal pane, run:

```bash
seq 1 1000
```

- [ ] **Step 3:** On iPhone Safari, open the terminal session. Acceptance:
  - Visible viewport shows roughly the bottom 30 lines (around `1000`)
  - Scrolling up (touch-drag) reveals earlier lines down to about line `500` (i.e., 500 lines total visible)
  - Lines below `500` are not present (oldest got dropped — expected)

- [ ] **Step 4:** Test CJK / wide chars: run `echo "中文测试 🎉 emoji"` repeated 50× in a loop. Verify no rendering corruption.

- [ ] **Step 5:** Test resize: rotate iPhone landscape ↔ portrait, confirm scrollback survives.

- [ ] **Step 6:** Test multi-session: open 2 panes, switch between them, both should retain scrollback independently.

- [ ] **Step 7:** Test idle: leave terminal idle for 10 seconds. Verify dedup kicks in (network panel: no repeated screen-replace messages while content unchanged).

- [ ] **Step 8:** If anything fails, fix and recommit per failure. Do not skip.

---

## Self-Review Checklist

Run before declaring plan complete:

- [ ] Every task has exact file paths with line ranges
- [ ] Every code change shows the actual code, not a description
- [ ] Spike results are referenced where they affect downstream tasks
- [ ] No "TBD", "appropriate error handling", or unspecified behavior
- [ ] User decisions (500 lines, 512KB, full snapshot) are honored at every layer
- [ ] All `RemoteTerminalHandle.fake` call sites are updated when struct grows (Task 4 Step 4)
- [ ] No new protocol message type was introduced (per architecture decision)

---

## Risk Notes

1. **Bandwidth**: each second sends up to 512KB if a 500-line CJK-heavy buffer changes. Existing dedup (`lastTextByKey`) skips unchanged content, so idle terminals send nothing. Active terminals at 40KB/s typical = 320 kbps — fine.
2. **xterm `reset()` clears scrollback**: each tick re-fills it from scratch via `write(500 lines)`. User's scroll position will jump to bottom on every update. If this is jarring, a follow-up task can preserve scroll position — out of scope here.
3. **Ghostty `GHOSTTY_POINT_SCREEN` semantics**: validated by Task 0 spike. If wrong tag chosen, Task 3 needs adjustment.
4. **iOS nested scroll**: validated by Task 1 spike. If `overflow:visible` alone isn't sufficient, Task 6 expands per spike.
